<script setup lang="ts">
import type { ContextMenuContentProps, ContextMenuContentEmits } from 'reka-ui'
import { ContextMenuPortal, ContextMenuContent, useForwardPropsEmits } from 'reka-ui'
const props = withDefaults(defineProps<ContextMenuContentProps>(), {
  avoidCollisions: true,
  collisionPadding: 12,
})
const emits = defineEmits<ContextMenuContentEmits>()
const forwarded = useForwardPropsEmits(props, emits)
</script>
<template>
  <ContextMenuPortal><ContextMenuContent v-bind="forwarded" class="luminous-surface-l3 z-50 max-h-[var(--reka-context-menu-content-available-height)] min-w-44 overflow-y-auto rounded-xl p-1.5 text-popover-foreground [&_[role=menuitem]]:flex [&_[role=menuitem]]:cursor-default [&_[role=menuitem]]:rounded-md [&_[role=menuitem]]:px-3 [&_[role=menuitem]]:py-2 [&_[role=menuitem]]:text-sm [&_[role=menuitem]]:outline-none [&_[role=menuitem][data-highlighted]]:bg-accent [&_[role=menuitem][data-disabled]]:opacity-40"><slot /></ContextMenuContent></ContextMenuPortal>
</template>
