"""What a plan and a model's price say about chat: the effort levels a model takes, the Free
plan's chat models and its context cap (docs/billing.md § Plans, § Models; docs/chat.md
§ Compaction). Every upstream call is stubbed (docs/testing.md § Cost safety)."""

from __future__ import annotations

import json

import pytest
import respx
from sqlalchemy import update

from sightread.billing.credits import parse_model_prices
from sightread.db.models import AgentSetting, Conversation, Message
from sightread.jobs import chat_compact
from tests.chat_helpers import (
    DONE,
    SUMMARY,
    chatting_client,
    conversation_row,
    detail,
    new_conversation,
    one_call,
    run_queued_turn,
    seed_document,
    send,
    set_clock,
    stub_messages,
)
from tests.conftest import CSRF_HEADERS, PAY_SETTINGS, TEST_MODEL_PRICES, grant_plan, sign_in

FIRST = "claude-code/claude-opus-5-5"
SMALL = "vendor/chat-model"


def prices_with(model: str, **extra) -> str:
    """The test price table with `extra` added to `model`'s entry."""
    table = json.loads(TEST_MODEL_PRICES)
    table[model] = {**table[model], **extra}
    return json.dumps(table)


def test_a_price_may_name_the_effort_levels_its_model_takes() -> None:
    entry = {"input": 1, "cache_read": 1, "cache_write": 1, "output": 1}
    taken = parse_model_prices(json.dumps({"m": {**entry, "efforts": ["medium", "high"]}}))
    assert taken["m"].efforts == ("medium", "high")
    assert parse_model_prices(json.dumps({"m": entry}))["m"].efforts is None
    for efforts in ([], ["high", "medium"], ["high", "high"], ["extreme"], "high", [1]):
        with pytest.raises(ValueError, match="efforts"):
            parse_model_prices(json.dumps({"m": {**entry, "efforts": efforts}}))


async def test_free_lists_only_its_models_and_starts_on_the_first_named(make_client) -> None:
    """Free lists the offered models `FREE_CHAT_MODELS` names, in the price table's order, its
    first named the default; a paid plan lists every one, the first the default. Parse and
    check answer neither field (docs/api.md)."""
    client = await sign_in(
        make_client(
            **PAY_SETTINGS,
            model_prices_json=prices_with(SMALL, efforts=["high"]),
            free_chat_models=f"{SMALL}, codex/gpt-5.5, vendor/not-in-the-catalog",
        )
    )
    models = (await client.get("/api/agents/chat/models")).json()
    assert models["default"] == SMALL
    assert models["data"] == [
        {"id": "codex/gpt-5.5", "name": None, "efforts": None},
        {"id": SMALL, "name": None, "efforts": ["high"]},
    ]
    assert set((await client.get("/api/agents/parse/models")).json()) == {"data"}
    refused = await client.put(
        "/api/agents/chat/settings", json={"model": FIRST}, headers=CSRF_HEADERS
    )
    assert refused.status_code == 400
    assert "plan" in refused.json()["error"]["message"]

    await grant_plan(client.app.state.sessionmaker, client.user_id)
    models = (await client.get("/api/agents/chat/models")).json()
    assert models["default"] == FIRST
    assert [m["id"] for m in models["data"]] == [FIRST, "codex/gpt-5.5", SMALL]
    saved = await client.put(
        "/api/agents/chat/settings", json={"model": FIRST}, headers=CSRF_HEADERS
    )
    assert saved.status_code == 200, saved.text

    every = await sign_in(make_client())
    assert (await every.get("/api/agents/chat/models")).json()["default"] == FIRST


@respx.mock
async def test_free_starts_on_its_default_and_runs_no_other_model(make_client) -> None:
    """A saved model Free does not run is passed over for its default; a conversation on
    one is refused until moved, and moving it to one is refused too."""
    client = await sign_in(make_client(free_chat_models=SMALL))
    client.document_id = await seed_document(client, client.user_id)
    async with client.app.state.sessionmaker() as db:
        db.add(AgentSetting(user_id=client.user_id, agent="chat", model=FIRST))
        await db.commit()
    requests, _ = stub_messages([DONE])
    conversation_id = await new_conversation(client)
    assert (await send(client, conversation_id, text="hi")).status_code == 202
    await run_queued_turn(client)
    assert (await conversation_row(client, conversation_id)).model == SMALL
    assert requests[0]["model"] == SMALL

    moved = await client.put(
        f"/api/conversations/{conversation_id}", json={"model": FIRST}, headers=CSRF_HEADERS
    )
    assert moved.status_code == 400
    async with client.app.state.sessionmaker() as db:
        await db.execute(
            update(Conversation).where(Conversation.id == conversation_id).values(model=FIRST)
        )
        await db.commit()
    refused = await send(client, conversation_id, text="again")
    assert refused.status_code == 400
    assert "plan" in refused.json()["error"]["message"]


@respx.mock
async def test_a_model_is_asked_only_for_a_level_it_takes(make_client) -> None:
    """The agent's effort when the model takes it, else the model's first level; the saved
    setting is left as it was (docs/billing.md § Models)."""
    client = await chatting_client(
        make_client(model_prices_json=prices_with(FIRST, efforts=["high", "max"]))
    )
    requests, _ = stub_messages([DONE, DONE])
    conversation_id = await new_conversation(client)
    await send(client, conversation_id, text="one")
    await run_queued_turn(client)
    assert requests[0]["output_config"] == {"effort": "high"}
    agents = (await client.get("/api/agents")).json()["agents"]
    assert next(a for a in agents if a["name"] == "chat")["settings"]["effort"] == "medium"

    saved = await client.put(
        "/api/agents/chat/settings", json={"effort": "max"}, headers=CSRF_HEADERS
    )
    assert saved.status_code == 200, saved.text
    await send(client, conversation_id, text="two")
    await run_queued_turn(client)
    assert requests[1]["output_config"] == {"effort": "max"}


@respx.mock
async def test_free_holds_a_conversation_to_its_context_cap(make_client) -> None:
    """A call that reached the cap makes the next the turn's last, with no tool; the ring
    measures against the cap; a send past it is refused while `/compact` is taken, and a
    paid plan has no cap (docs/billing.md § Plans, *Chat context*)."""
    # Every stubbed call reports 100 input and 5 output tokens: 105 of context.
    client = await chatting_client(make_client(**PAY_SETTINGS, free_context_tokens=100))
    requests, _ = stub_messages(
        [
            one_call("v1", "str_replace_based_edit_tool", {"command": "view", "path": "/x"}),
            DONE,
            SUMMARY,
        ]
    )
    conversation_id = await new_conversation(client)
    await send(client, conversation_id, text="one")
    await run_queued_turn(client)
    assert "tool_choice" not in requests[0]
    assert requests[1]["tool_choice"] == {"type": "none"}
    payload = (await detail(client, conversation_id))["conversation"]
    assert payload["context_tokens"] == 105
    assert payload["context_window"] == 100

    refused = await send(client, conversation_id, text="two")
    assert refused.status_code == 409
    assert refused.json()["error"]["type"] == "context_full"
    compacted = await send(client, conversation_id, text="", command="compact")
    assert compacted.status_code == 202, compacted.text
    await run_queued_turn(client)
    assert "tool_choice" not in requests[2]

    await grant_plan(client.app.state.sessionmaker, client.user_id)
    other = await new_conversation(client)
    payload = (await detail(client, other))["conversation"]
    assert payload["context_window"] == client.app.state.settings.chat_context_window_tokens


@respx.mock
async def test_a_full_conversation_with_nothing_to_compact_still_takes_a_send(make_client) -> None:
    """Refusing it would leave a conversation neither a send nor `/compact` can continue."""
    client = await chatting_client(make_client(free_context_tokens=100))
    stub_messages([DONE])
    conversation_id = await new_conversation(client)
    async with client.app.state.sessionmaker() as db:
        await db.execute(
            update(Conversation)
            .where(Conversation.id == conversation_id)
            .values(context_tokens=500)
        )
        await db.commit()
    assert (await send(client, conversation_id, text="go on")).status_code == 202


async def test_the_idle_pass_leaves_a_model_the_plan_does_not_run(make_client) -> None:
    client = await chatting_client(make_client(**PAY_SETTINGS))
    conversation_id = await new_conversation(client)
    async with client.app.state.sessionmaker() as db:
        db.add_all(
            [
                Message(conversation_id=conversation_id, role="user", content=[]),
                Message(conversation_id=conversation_id, role="assistant", content=[]),
            ]
        )
        await db.execute(
            update(Conversation).where(Conversation.id == conversation_id).values(model=FIRST)
        )
        await db.commit()
    settings = client.app.state.settings
    await set_clock(
        client, conversation_id, warm_for=60, tokens=settings.chat_idle_compact_min_tokens
    )
    restricted = settings.model_copy(update={"free_chat_models": SMALL})
    sessionmaker = client.app.state.sessionmaker
    assert await chat_compact.idle_compact_once(sessionmaker, restricted) == 0
    # The same conversation is taken where the plan runs its model.
    await set_clock(
        client, conversation_id, warm_for=60, tokens=settings.chat_idle_compact_min_tokens
    )
    assert await chat_compact.idle_compact_once(sessionmaker, settings) == 1
