<script setup lang="ts">
/**
 * The find bar (docs/web.md § Result viewer, *Find and copy*): the field, the counter and the
 * steps, with no search of its own. The Markdown view's find and the original's each run their
 * search and draw this.
 *
 * A floating surface, positioned by its caller: it hovers over the pane rather than taking a
 * row above it, because a reader who opens a search to find the paragraph they are looking at
 * must not have that paragraph move first.
 */
defineProps<{
  placeholder: string
  /** The field's accessible name. */
  label: string
  /** What the counter reads: *2 / 14*, *No results*, or nothing. */
  count: string
  /** There is a hit to step to. */
  canStep: boolean
}>()

const emit = defineEmits<{ step: [delta: 1 | -1]; close: [] }>()

const query = defineModel<string>({ required: true })

const { t } = useI18n()
const field = ref<HTMLInputElement | null>(null)

function onKey(event: KeyboardEvent): void {
  if (event.key === 'Escape') {
    // The dialog closes on Escape from a listener on `document`. A search you are still
    // inside must not take the whole document with it, so this one stops here.
    event.stopPropagation()
    emit('close')
    return
  }
  if (event.key === 'Enter') {
    event.preventDefault()
    emit('step', event.shiftKey ? -1 : 1)
  }
}

function focus(): void {
  field.value?.focus()
  field.value?.select()
}

onMounted(focus)

defineExpose({ focus })
</script>

<template>
  <div class="find">
    <UiIcon class="find-glyph" name="search" />
    <!-- A plain input, not `UiTextInput`: this is a toolbar field that has to read as part
         of the bar it sits in, not a bordered control on a form. -->
    <input
      ref="field"
      v-model="query"
      class="find-field"
      type="text"
      autocomplete="off"
      spellcheck="false"
      :placeholder="placeholder"
      :aria-label="label"
      @keydown="onKey"
    >
    <span class="find-count tabular" aria-live="polite">{{ count }}</span>
    <UiButton
      variant="ghost"
      size="sm"
      icon-only
      :label="t('viewer.findPrev')"
      :disabled="!canStep"
      @click="emit('step', -1)"
    >
      <template #icon><UiIcon name="chevron-up" /></template>
    </UiButton>
    <UiButton
      variant="ghost"
      size="sm"
      icon-only
      :label="t('viewer.findNext')"
      :disabled="!canStep"
      @click="emit('step', 1)"
    >
      <template #icon><UiIcon name="chevron-down" /></template>
    </UiButton>
    <UiButton variant="ghost" size="sm" icon-only :label="t('viewer.findClose')" @click="emit('close')">
      <template #icon><UiIcon name="close" /></template>
    </UiButton>
  </div>
</template>

<style scoped>
/* A glass capsule over the document, as the reader's toolbar is: it hovers over the page
   rather than being cut into it (docs/web.md § Design system, *Glass is for what floats*). */
.find {
  display: flex;
  align-items: center;
  gap: var(--space-1);
  height: var(--control-height-lg);
  padding: 0 var(--space-1) 0 var(--space-4);
  border-radius: var(--radius-full);
  background: var(--glass);
  box-shadow: var(--shadow-glass), var(--shadow-menu);
  -webkit-backdrop-filter: var(--glass-blur);
  backdrop-filter: var(--glass-blur);
  animation: find-in var(--duration-fast) var(--ease-enter);
}

/* Without blur support the translucency would leave text over text, so it goes opaque. */
@supports not (backdrop-filter: blur(1px)) {
  .find {
    background: var(--paper);
  }
}

@keyframes find-in {
  from {
    opacity: 0;
    transform: translateY(-4px);
  }
}

.find-glyph {
  flex-shrink: 0;
  width: 15px;
  height: 15px;
  color: var(--faint);
}

.find-field {
  flex: 1;
  min-width: 0;
  height: var(--control-height-sm);
  border: none;
  background: transparent;
  color: var(--ink);
  font-size: var(--text-sm);
}

.find-field:focus {
  /* The bar is the field: a ring around the input alone would draw a box inside a box. */
  outline: none;
}

.find-field::placeholder {
  color: var(--faint);
}

.find-count {
  flex-shrink: 0;
  padding-inline: var(--space-1);
  color: var(--faint);
  font-size: var(--text-2xs);
  white-space: nowrap;
}

/* Safari on iOS zooms into a field smaller than 16px. */
@media (pointer: coarse) {
  .find-field {
    font-size: 16px;
  }
}
</style>

<style>
/* Unscoped on purpose: `::highlight()` paints ranges that live inside the *document's*
   elements, which carry the result viewer's scope attribute rather than this component's, so
   a scoped rule would match nothing. Only the properties the spec allows on a highlight
   pseudo are set here: `background-color`, not the `background` shorthand. */
::highlight(sightread-find) {
  background-color: var(--find);
}

::highlight(sightread-find-current) {
  background-color: var(--find-current);
  color: var(--find-current-fg);
}
</style>
