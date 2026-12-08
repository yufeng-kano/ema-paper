"""A subagent's run: a nested loop inside one `subagent` call of a turn (docs/chat.md
§ Subagents).

It is the turn's loop in miniature — the same request shape, the same streaming, cancel
polling and billing (`chat_runner`'s own) — with two differences that are the point of
it: its messages are never stored (what the conversation keeps is the call and its
result), and its events carry `parent`, the id of the call that started it, so the panel
can draw its steps — and the diff cards of a subagent that writes — inside its card. Its
tools are the subset it was given; it writes only if it may, through the agent's own
paths, one write of the turn at a time (`chat_runner.run_writer`).
"""

from __future__ import annotations

import json
import logging
import time

from ..agents import chat as chat_agent
from ..agents import subagents as subagent_defs
from ..billing import ledger
from ..upstream.client import PaymentRequired, RateLimited, UpstreamError, effort_for
from ..workspace import git
from . import chat_runner, chat_tools

logger = logging.getLogger(__name__)

# What the stored record keeps of a run: enough for the panel to draw it, bounded however
# long the run was (docs/chat.md § Subagents).
STEPS_MAX = 200
NOTE_MAX_CHARS = 600
INPUT_MAX_CHARS = 2000
# A long text field of an input — a write's new text — as the record keeps it: the step's
# label needs the command and the path, and its diff comes from the `edit` event.
FIELD_MAX_CHARS = 200
READ_ONLY = "This subagent can only read: the editor answers `view` here."
EDITOR = "str_replace_based_edit_tool"
IMAGE_RUN_BUDGET_SPENT = "This subagent's image budget is spent; report with what you have seen."
NO_REPORT = "The subagent finished without a report."
CREDITS_SPENT = (
    "The account's credits are spent and the tool calls left to this turn are used; the "
    "subagent stopped here."
)


def _bounded_input(value: object) -> object:
    """A tool call's input as the record keeps it: as it was, unless it is long — then with
    its long text fields cut, so the step still reads as what it did, and cut whole only
    when that is not enough."""
    try:
        encoded = json.dumps(value, ensure_ascii=False)
    except (TypeError, ValueError):
        return {}
    if len(encoded) <= INPUT_MAX_CHARS:
        return value
    if isinstance(value, dict):
        cut = {
            key: field[:FIELD_MAX_CHARS] if isinstance(field, str) else field
            for key, field in value.items()
        }
        if len(json.dumps(cut, ensure_ascii=False)) <= INPUT_MAX_CHARS:
            return cut
    return encoded[:INPUT_MAX_CHARS]


async def _run_one(
    ctx: chat_runner.TurnContext,
    definition: subagent_defs.ResolvedSubagent,
    block: dict,
    malformed: set[str],
) -> chat_tools.ToolOutcome:
    name = block.get("name")
    tool_input = block.get("input") if isinstance(block.get("input"), dict) else {}
    if str(block.get("id")) in malformed:
        return chat_tools.ToolOutcome(chat_runner.MALFORMED_INPUT, is_error=True)
    # A library conversation has no document for `view_page` and `view_figure` to read:
    # taken out of every subagent's tools there (docs/chat.md § Library conversations).
    if name not in definition.tools or (
        ctx.document is None and name in chat_agent.DOCUMENT_TOOL_NAMES
    ):
        return chat_tools.ToolOutcome(
            f"{name!r} is not one of this subagent's tools", is_error=True
        )
    if name == "view_page":
        return await chat_runner.view_page(ctx, tool_input)
    if name == "view_figure":
        return await chat_runner.view_figure(ctx, tool_input)
    if _writes(definition, block):
        # The agent's own paths: a revision per write, the shell under the user's locks.
        return await chat_runner.run_mutating(ctx, str(name), tool_input)
    # The editor, for `view` alone, to a subagent that may not change files (docs/chat.md
    # § Subagents).
    if tool_input.get("command") != "view":
        return chat_tools.ToolOutcome(READ_ONLY, is_error=True)
    # An image it views is the run's to budget (`chat_runner.ImageBudget`); the crop
    # commands only to one with a shell (docs/chat.md § Subagents).
    shell = _has_shell(ctx, definition)
    return await chat_tools.run_editor(
        ctx.paths.root,
        tool_input,
        f"{git.AGENT_AUTHOR_PREFIX}{ctx.conversation.id}",
        max_chars=ctx.settings.chat_tool_result_max_chars,
        max_bytes=ctx.settings.content_max_bytes,
        images=chat_runner.editor_images(ctx, shell=shell),
    )


def _has_shell(ctx: chat_runner.TurnContext, definition: subagent_defs.ResolvedSubagent) -> bool:
    """The shell only to one that may change files, and only where there is a sandbox: a
    tool the harness cannot run is never offered (docs/chat.md § Subagents)."""
    return definition.writes and "bash" in definition.tools and ctx.sandbox is not None


def _writes(definition: subagent_defs.ResolvedSubagent, block: dict) -> bool:
    """A call that may change files: the shell, or an editor command other than `view`, of a
    subagent that may change files."""
    if not definition.writes:
        return False
    tool_input = block.get("input") if isinstance(block.get("input"), dict) else {}
    return block.get("name") == "bash" or (
        block.get("name") == EDITOR and tool_input.get("command") != "view"
    )


async def _run_one_guarded(
    ctx: chat_runner.TurnContext,
    definition: subagent_defs.ResolvedSubagent,
    block: dict,
    malformed: set[str],
) -> chat_tools.ToolOutcome:
    """A tool that raises answers an error result, as the turn's own do."""
    try:
        return await _run_one(ctx, definition, block, malformed)
    except chat_runner.TurnCancelled:
        raise
    except Exception:  # any failure is this tool's, never the run's
        logger.exception("a subagent's %s failed in turn %s", block.get("name"), ctx.turn.id)
        return chat_tools.ToolOutcome(chat_runner.TOOL_FAILED, is_error=True)


async def _run_tools(
    ctx: chat_runner.TurnContext,
    parent: str,
    definition: subagent_defs.ResolvedSubagent,
    tool_uses: list[dict],
    malformed: set[str],
    steps_by_id: dict[str, dict],
    images: chat_runner.ImageBudget,
) -> list[dict]:
    """One round of the run's calls (`chat_runner.run_round`), against the run's own image
    budget and the turn's credits; its events carry `parent`, and each step of the record
    is marked as its call ended."""
    may_run = ctx.round_admission(len(tool_uses))
    images.start_round()

    async def report(block: dict, outcome: chat_tools.ToolOutcome) -> dict:
        tool_use_id = str(block.get("id"))
        result = await chat_runner.report_tool(
            ctx, tool_use_id, block.get("name"), outcome, parent=parent
        )
        if tool_use_id in steps_by_id:
            steps_by_id[tool_use_id]["is_error"] = outcome.is_error
        return result

    async def run(index: int, block: dict) -> dict:
        # Only a page or a figure is refused ahead for a spent budget, as in the turn's own
        # round: an editor `view` of a text file still runs. A write is admitted when its
        # turn at the gate has come, as the turn's own writes are, and reported inside the
        # shielded writer: an `edit` the deadline interrupted is still announced before the
        # terminal event.
        refusal = images.refusal() if block.get("name") in chat_runner.IMAGE_READ_TOOLS else None
        if refusal is None and not may_run(index):
            # Past the turn's allowance once the credits ran out (docs/billing.md § A chat
            # turn).
            refusal = chat_tools.ToolOutcome(chat_runner.NOT_RUN_OUT_OF_CREDITS, is_error=True)
        outcome = refusal or await _run_one_guarded(ctx, definition, block, malformed)
        return await report(block, images.admit(outcome))

    return await chat_runner.run_round(
        ctx, tool_uses, is_write=lambda block: _writes(definition, block), run=run
    )


async def run_subagent(
    ctx: chat_runner.TurnContext, tool_use_id: str, tool_input: dict
) -> chat_tools.ToolOutcome:
    """One `subagent` call: the subagent named, on the task given, to its report."""
    name = tool_input.get("name")
    task = tool_input.get("task")
    definition = ctx.subagents.get(name.strip()) if isinstance(name, str) else None
    if definition is None:
        return chat_tools.ToolOutcome(
            f"No subagent named {name!r}; the system prompt lists the ones there are.",
            is_error=True,
        )
    if not isinstance(task, str) or not task.strip():
        return chat_tools.ToolOutcome("subagent needs a `task`", is_error=True)

    started = time.monotonic()
    model = definition.model or ctx.model
    if model not in ctx.settings.model_prices:
        # Never a call nobody priced (docs/billing.md § Models): the reader may save any
        # id of the catalog for a subagent, and an unpriced one would run for nothing.
        return chat_tools.ToolOutcome(
            f"The subagent's model {model} is not priced on this deployment; give the "
            "subagent another model, or none to run on the conversation's.",
            is_error=True,
        )
    if ctx.plan is not None and not ledger.runs_chat_model(ctx.settings, ctx.plan, model):
        # Nor one the reader's plan does not run (docs/billing.md § Plans, *Chat models*).
        return chat_tools.ToolOutcome(
            f"The subagent's model {model} is not on the reader's plan; give the subagent "
            "another model, or none to run on the conversation's.",
            is_error=True,
        )
    shell = _has_shell(ctx, definition)
    system = [
        {
            "type": "text",
            "text": subagent_defs.render_system(
                definition.prompt,
                ctx.facts,
                writes=definition.writes,
                shell=shell,
                library=ctx.document is None,
            ),
            "cache_control": {"type": "ephemeral", "ttl": chat_agent.CACHE_TTL},
        }
    ]
    tools = [
        tool
        for tool in chat_agent.SUBAGENT_TOOLS
        if tool["name"] in definition.tools
        and (tool["name"] != "bash" or shell)
        and (ctx.document is not None or tool["name"] not in chat_agent.DOCUMENT_TOOL_NAMES)
    ]
    messages: list[dict] = [{"role": "user", "content": [{"type": "text", "text": task.strip()}]}]
    steps: list[dict] = []
    calls = 0
    images = chat_runner.ImageBudget(
        ctx.settings.chat_image_round_max_bytes,
        ctx.settings.chat_image_turn_max_bytes,
        IMAGE_RUN_BUDGET_SPENT,
    )
    report = ""
    note: str | None = None

    def record() -> dict:
        return {
            "name": definition.name,
            "model": model,
            "steps": steps[:STEPS_MAX],
            "tool_calls": calls,
            "elapsed_ms": int((time.monotonic() - started) * 1000),
        }

    while True:
        if await chat_runner._cancelled(ctx):
            raise chat_runner.TurnCancelled()
        if ctx.overdraft_spent():
            # The credits ran out and the turn's tool calls allowed after them are used:
            # no further call, the run reports what it has (docs/billing.md § A chat turn).
            note = CREDITS_SPENT
            break
        body = {
            "model": model,
            "max_tokens": ctx.settings.chat_max_output_tokens,
            "system": system,
            "tools": tools,
            "messages": messages,
            "thinking": {"type": "adaptive", "display": "updates"},
            "output_config": {"effort": effort_for(ctx.settings, model, ctx.effort)},
            "fallbacks": "default",
            "cache_control": {"type": "ephemeral", "ttl": chat_agent.CACHE_TTL},
        }
        try:
            completed = await chat_runner._call_model(ctx, body, parent=tool_use_id)
        except chat_runner.TurnOutOfCredits:
            note = CREDITS_SPENT
            break
        except PaymentRequired:
            return chat_tools.ToolOutcome(
                "The subagent could not run: the upstream reported exhausted credits.",
                is_error=True,
                subagent=record(),
            )
        except (RateLimited, UpstreamError) as exc:
            reason = str(exc) or "the upstream rate-limited"
            return chat_tools.ToolOutcome(
                f"The subagent's model call failed: {reason}", is_error=True, subagent=record()
            )
        # Billed as its stream closed (`chat_runner._stream_once`), whether or not anything
        # of it is used, under the model it ran on, not the conversation's (docs/chat.md
        # § Subagents). A reply that named no model is the one asked for.
        if not completed.model:
            completed.model = model
        if await chat_runner._cancelled(ctx):
            raise chat_runner.TurnCancelled()
        if completed.model != model:
            # A fallback answered: the blocks the run replays are that model's now.
            model = completed.model

        tool_uses = [block for block in completed.content if block.get("type") == "tool_use"]
        content = completed.content
        if completed.stop_reason == "max_tokens":
            # A call cut with the limit is never run, as in the turn's own loop.
            content = [block for block in content if block.get("type") != "tool_use"]
        steps_by_id: dict[str, dict] = {}
        for block in content:
            if block.get("type") == "thinking":
                text = str(block.get("thinking") or "").strip()
                if text:
                    steps.append({"type": "note", "text": text[:NOTE_MAX_CHARS]})
            elif block.get("type") == "tool_use":
                step = {
                    "type": "tool",
                    # What joins the step to its `edit` event, and so to its diff card.
                    "id": str(block.get("id")),
                    "name": block.get("name"),
                    "input": _bounded_input(block.get("input")),
                    "is_error": None,
                }
                steps.append(step)
                steps_by_id[str(block.get("id"))] = step
        # The report is the last answer that said anything (docs/chat.md § Subagents).
        said = [
            str(block.get("text") or "").strip()
            for block in content
            if block.get("type") == "text" and str(block.get("text") or "").strip()
        ]
        if said:
            report = "\n\n".join(said)
        if content:
            messages.append({"role": "assistant", "content": content})

        stop = completed.stop_reason
        if stop in ("end_turn", "stop_sequence"):
            break
        if stop == "max_tokens":
            note = "The subagent's answer reached the output limit; this is what it had."
            break
        if stop == "refusal":
            return chat_tools.ToolOutcome(
                "The subagent declined the task.", is_error=True, subagent=record()
            )
        if stop != "tool_use" or not tool_uses:
            return chat_tools.ToolOutcome(
                f"The subagent stopped unexpectedly ({stop}).", is_error=True, subagent=record()
            )
        calls += len(tool_uses)
        cap = ctx.settings.chat_subagent_max_tool_calls
        if calls > cap:
            # The calls past the cap are never run; the record says so rather than
            # leaving them pending.
            for step in steps_by_id.values():
                step["is_error"] = True
            note = f"The subagent made more than {cap} tool calls and was stopped here."
            break
        results = await _run_tools(
            ctx,
            tool_use_id,
            definition,
            tool_uses,
            completed.malformed_tool_uses,
            steps_by_id,
            images,
        )
        messages.append({"role": "user", "content": results})

    answer = report.strip() or NO_REPORT
    if note is not None:
        answer = f"{answer}\n\n[{note}]"
    return chat_tools.ToolOutcome(answer, subagent=record())
