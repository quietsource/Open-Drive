<script setup>
import { ref, onMounted, onBeforeUnmount, watch, nextTick, computed } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Icon from '../components/Icon.vue'
import Dialog from '../components/Dialog.vue'
import { useNotes } from '../stores/notes'
import { onChange } from '../lib/ws'
import { blank, clean, newId, notePath, parse } from '../lib/notefmt'
import { encodePath } from '../lib/api'
import { t } from '../lib/i18n'
const route = useRoute(); const router = useRouter(); const notes = useNotes()
const id = computed(() => String(route.params.id))
const note = ref(null); const rev = ref(0); const body = ref(null)
const state = ref('saved')            // saved | dirty | saving | error | offline
const notice = ref(''); const confirmDel = ref(false); const linkDlg = ref(null); const missing = ref(false)
const block = ref('p'); const fmt = ref({})
let dirty = false, saveTimer = 0, saving = null, off, alive = true

async function load() {
  missing.value = false
  try {
    if (route.query.new) { note.value = blank(id.value); rev.value = 0; state.value = 'saved' }
    else { const r = await notes.open(id.value); note.value = r.note; rev.value = r.rev; state.value = 'saved' }
  } catch { missing.value = true; return }
  await nextTick(); if (body.value) body.value.innerHTML = note.value.html
  if (route.query.new) { dirty = false; (document.querySelector('.ntitle'))?.focus() }
}
function touch() { dirty = true; state.value = 'dirty'; clearTimeout(saveTimer); saveTimer = setTimeout(flush, 900) }
function onInput() { note.value.html = body.value.innerHTML; touch() }
async function flush() {
  clearTimeout(saveTimer)
  if (saving) { await saving; if (!dirty) return }
  if (!dirty || !note.value) return
  dirty = false; state.value = 'saving'
  const mine = { ...note.value, html: clean(body.value ? body.value.innerHTML : note.value.html) }
  saving = (async () => {
    try {
      const r = await notes.save(mine, rev.value)
      rev.value = r.rev; note.value.updated = mine.updated; note.value.text = mine.text
      if (route.query.new) router.replace({ params: { id: id.value }, query: {} })
      if (r.conflict) await resolveConflict(r)
      if (state.value === 'saving') state.value = dirty ? 'dirty' : 'saved'
    } catch (e) { dirty = true; state.value = e instanceof TypeError ? 'offline' : 'error'; saveTimer = setTimeout(flush, 5000) }
  })()
  await saving; saving = null
}
/** Two devices edited at once: Open Drive kept both versions. Show the winner here and keep the other as a new note. */
async function resolveConflict(r) {
  try {
    const res = await fetch(`/api/v1/file${encodePath(r.conflict)}`, { credentials: 'same-origin' })
    if (res.ok) {
      const other = parse(await res.text()); other.id = newId(); other.title = (other.title || t('notes.untitled')) + ' ' + t('notes.conflictcopy'); other.updated = Date.now()
      await notes.save(other, 0)
    }
  } catch { /* the other version still exists in the .conflicts folder */ }
  if (r.outcome === 'conflict-lost') { const x = await notes.open(id.value); note.value = x.note; rev.value = x.rev; if (body.value) body.value.innerHTML = x.note.html }
  notice.value = t('notes.conflict')
}
function remoteChange(m) {
  if (!String(m.path || '').endsWith(`/${id.value}.odnote`) || dirty || saving || !note.value || (m.op && m.op !== 'put')) return
  notes.open(id.value).then((x) => { if (x.rev !== rev.value && !dirty) { note.value = x.note; rev.value = x.rev; body.value.innerHTML = x.note.html; notice.value = t('notes.updatedElsewhere') } }).catch(() => {})
}
// ---- formatting (the browser's own editing commands: undo, IME, spell-check and paste all keep working) ----
const run = (cmd, v = null) => { body.value.focus(); document.execCommand(cmd, false, v); onInput(); sense() }
function setBlock(tag) { run('formatBlock', tag === 'p' ? 'P' : tag.toUpperCase()) }
function checklist() {
  body.value.focus(); document.execCommand('insertUnorderedList')
  const sel = getSelection(); let n = sel.anchorNode; while (n && n !== body.value && n.nodeName !== 'UL') n = n.parentNode
  if (n && n.nodeName === 'UL') { if (n.hasAttribute('data-check')) n.removeAttribute('data-check'); else n.setAttribute('data-check', '1') }
  onInput(); sense()
}
function sense() {
  if (!body.value || !body.value.contains(getSelection().anchorNode)) return
  const q = (c) => { try { return document.queryCommandState(c) } catch { return false } }
  fmt.value = { b: q('bold'), i: q('italic'), u: q('underline'), s: q('strikeThrough'), ul: q('insertUnorderedList'), ol: q('insertOrderedList'), l: q('justifyLeft'), c: q('justifyCenter'), r: q('justifyRight') }
  let v = ''; try { v = (document.queryCommandValue('formatBlock') || '').toLowerCase() } catch {}
  block.value = ['h1', 'h2', 'h3', 'blockquote', 'pre'].includes(v) ? v : 'p'
}
function askLink() { const s = getSelection(); linkDlg.value = { url: 'https://', range: s.rangeCount ? s.getRangeAt(0).cloneRange() : null } }
function applyLink() {
  const d = linkDlg.value; linkDlg.value = null; if (!d || !/^(https?:\/\/|mailto:)\S+/i.test(d.url)) return
  body.value.focus(); const s = getSelection(); if (d.range) { s.removeAllRanges(); s.addRange(d.range) }
  if (s.isCollapsed) document.execCommand('insertHTML', false, `<a href="${d.url.replace(/"/g, '')}">${d.url.replace(/[<>&"]/g, '')}</a>`); else document.execCommand('createLink', false, d.url)
  onInput()
}
function onClick(e) {
  const li = e.target.closest?.('li'); if (li && li.parentNode.hasAttribute?.('data-check') && e.offsetX < 28) { li.getAttribute('data-done') === '1' ? li.removeAttribute('data-done') : li.setAttribute('data-done', '1'); onInput() }
  const a = e.target.closest?.('a[href]'); if (a && (e.ctrlKey || e.metaKey)) window.open(a.href, '_blank', 'noopener')
}
function onPaste(e) {   // paste text and basic structure, never foreign styles or scripts
  const html = e.clipboardData.getData('text/html'); if (!html) return
  e.preventDefault(); document.execCommand('insertHTML', false, clean(html)); onInput()
}
function onKey(e) {
  const mod = e.ctrlKey || e.metaKey
  if (mod && e.key.toLowerCase() === 'k') { e.preventDefault(); askLink() }
  if (mod && e.key.toLowerCase() === 's') { e.preventDefault(); flush() }
}
async function togglePin() { note.value.pinned = !note.value.pinned; touch() }
async function remove() { confirmDel.value = false; dirty = false; clearTimeout(saveTimer); if (rev.value) await notes.trash(id.value); router.replace('/notes') }
async function back() { await flush(); router.push('/notes') }
const label = computed(() => ({ saved: t('notes.saved'), dirty: t('notes.editing'), saving: t('notes.saving'), error: t('notes.error'), offline: t('notes.offline') }[state.value]))
onMounted(() => { load(); off = onChange(remoteChange); document.addEventListener('selectionchange', sense); window.addEventListener('beforeunload', beforeUnload) })
function beforeUnload(e) { if (dirty || saving) { flush(); e.preventDefault(); e.returnValue = '' } }
onBeforeUnmount(() => { alive = false; off && off(); document.removeEventListener('selectionchange', sense); window.removeEventListener('beforeunload', beforeUnload); if (dirty) flush() })
watch(id, () => { dirty = false; load() })
const title = computed({ get: () => note.value?.title || '', set: (v) => { note.value.title = v; touch() } })
</script>
<template>
  <div class="ed">
    <div v-if="missing" class="gone"><Icon name="material-symbols:sticky-note-2-outline" :size="64" /><h2>{{ t('notes.missing') }}</h2><router-link class="btn tonal" to="/notes">{{ t('notes.back') }}</router-link></div>
    <template v-else-if="note">
      <header class="top">
        <button class="icon-btn" :aria-label="t('notes.back')" @click="back"><Icon name="material-symbols:arrow-back" /></button>
        <input v-model="title" class="ntitle" :placeholder="t('notes.untitled')" :aria-label="t('notes.title')" maxlength="200" @keydown.enter.prevent="body.focus()" />
        <span class="status" :class="state" role="status"><Icon :name="state === 'saved' ? 'material-symbols:cloud-done-outline' : state === 'error' || state === 'offline' ? 'material-symbols:cloud-off-outline' : 'material-symbols:cloud-sync-outline'" :size="20" />{{ label }}</span>
        <button class="icon-btn" :class="{ on: note.pinned }" :aria-label="t('notes.pin')" :aria-pressed="note.pinned" @click="togglePin"><Icon name="material-symbols:push-pin-outline" /></button>
        <button class="icon-btn" :aria-label="t('action.delete')" @click="confirmDel = true"><Icon name="material-symbols:delete-outline" /></button>
      </header>
      <div class="tb" role="toolbar" :aria-label="t('notes.format')" @mousedown.prevent>
        <button class="icon-btn" :aria-label="t('notes.undo')" @click="run('undo')"><Icon name="material-symbols:undo" :size="20" /></button>
        <button class="icon-btn" :aria-label="t('notes.redo')" @click="run('redo')"><Icon name="material-symbols:redo" :size="20" /></button>
        <i class="sep" />
        <select class="blk" :value="block" :aria-label="t('notes.style')" @change="setBlock($event.target.value)" @mousedown.stop>
          <option value="p">{{ t('notes.normal') }}</option><option value="h1">{{ t('notes.h1') }}</option><option value="h2">{{ t('notes.h2') }}</option><option value="h3">{{ t('notes.h3') }}</option><option value="blockquote">{{ t('notes.quote') }}</option>
        </select>
        <i class="sep" />
        <button class="icon-btn" :class="{ on: fmt.b }" :aria-label="t('notes.bold')" :aria-pressed="!!fmt.b" @click="run('bold')"><Icon name="material-symbols:format-bold" :size="20" /></button>
        <button class="icon-btn" :class="{ on: fmt.i }" :aria-label="t('notes.italic')" :aria-pressed="!!fmt.i" @click="run('italic')"><Icon name="material-symbols:format-italic" :size="20" /></button>
        <button class="icon-btn" :class="{ on: fmt.u }" :aria-label="t('notes.underline')" :aria-pressed="!!fmt.u" @click="run('underline')"><Icon name="material-symbols:format-underlined" :size="20" /></button>
        <button class="icon-btn" :class="{ on: fmt.s }" :aria-label="t('notes.strike')" :aria-pressed="!!fmt.s" @click="run('strikeThrough')"><Icon name="material-symbols:format-strikethrough" :size="20" /></button>
        <i class="sep" />
        <button class="icon-btn" :class="{ on: fmt.ul }" :aria-label="t('notes.bullets')" @click="run('insertUnorderedList')"><Icon name="material-symbols:format-list-bulleted" :size="20" /></button>
        <button class="icon-btn" :class="{ on: fmt.ol }" :aria-label="t('notes.numbers')" @click="run('insertOrderedList')"><Icon name="material-symbols:format-list-numbered" :size="20" /></button>
        <button class="icon-btn" :aria-label="t('notes.checklist')" @click="checklist"><Icon name="material-symbols:checklist" :size="20" /></button>
        <i class="sep" />
        <button class="icon-btn" :class="{ on: fmt.l }" :aria-label="t('notes.alignLeft')" @click="run('justifyLeft')"><Icon name="material-symbols:format-align-left" :size="20" /></button>
        <button class="icon-btn" :class="{ on: fmt.c }" :aria-label="t('notes.alignCenter')" @click="run('justifyCenter')"><Icon name="material-symbols:format-align-center" :size="20" /></button>
        <button class="icon-btn" :class="{ on: fmt.r }" :aria-label="t('notes.alignRight')" @click="run('justifyRight')"><Icon name="material-symbols:format-align-right" :size="20" /></button>
        <i class="sep" />
        <button class="icon-btn" :aria-label="t('notes.link')" @click="askLink"><Icon name="material-symbols:link" :size="20" /></button>
        <button class="icon-btn" :aria-label="t('notes.clearfmt')" @click="run('removeFormat')"><Icon name="material-symbols:format-clear" :size="20" /></button>
      </div>
      <div v-if="notice" class="notice" role="status"><Icon name="material-symbols:info-outline" :size="20" /><span class="grow">{{ notice }}</span><button class="btn sm" @click="notice = ''">{{ t('action.close') }}</button></div>
      <div class="canvas"><article class="page">
        <div ref="body" class="doc" contenteditable="true" role="textbox" aria-multiline="true" :aria-label="t('notes.body')" spellcheck="true" :data-ph="t('notes.placeholder')"
             @input="onInput" @click="onClick" @paste="onPaste" @keydown="onKey" @blur="flush" />
      </article></div>
    </template>
    <Dialog v-if="confirmDel" :title="t('notes.deleteTitle')" @close="confirmDel = false">
      <p>{{ t('notes.deleteBody') }}</p>
      <template #actions><button class="btn" @click="confirmDel = false">{{ t('action.cancel') }}</button><button class="btn filled danger" @click="remove">{{ t('action.delete') }}</button></template>
    </Dialog>
    <Dialog v-if="linkDlg" :title="t('notes.link')" @close="linkDlg = null">
      <label class="field"><input v-model="linkDlg.url" class="url" type="url" :aria-label="t('notes.link')" autofocus @keydown.enter.prevent="applyLink" /></label>
      <template #actions><button class="btn" @click="linkDlg = null">{{ t('action.cancel') }}</button><button class="btn filled" @click="applyLink">{{ t('notes.apply') }}</button></template>
    </Dialog>
  </div>
</template>
<style scoped>
.ed { height: 100%; display: flex; flex-direction: column; min-height: 0; }
.top { display: flex; align-items: center; gap: 8px; padding: 8px 16px 4px 8px; }
.ntitle { flex: 1; min-width: 0; height: 40px; border: 0; border-radius: var(--r-sm); background: transparent; font: 400 18px/24px var(--font); color: inherit; padding: 0 8px; } .ntitle:hover { outline: 1px solid var(--md-outline-variant); } .ntitle:focus { outline: 2px solid var(--md-primary); }
.status { display: inline-flex; align-items: center; gap: 6px; font-size: 12px; color: var(--md-on-surface-variant); white-space: nowrap; } .status.error, .status.offline { color: var(--md-error); }
.tb { display: flex; align-items: center; gap: 2px; flex-wrap: wrap; margin: 4px 16px 8px; padding: 4px 10px; background: var(--md-surface-container-high); border-radius: var(--r-full); }
.tb .icon-btn { width: 32px; height: 32px; } .sep { width: 1px; height: 20px; background: var(--md-outline-variant); margin: 0 6px; }
.blk { height: 32px; border: 0; border-radius: var(--r-sm); background: transparent; font: 400 14px var(--font); color: inherit; padding: 0 6px; cursor: pointer; } .blk:hover { background: color-mix(in srgb, var(--md-on-surface) 8%, transparent); }
.notice { display: flex; align-items: center; gap: 8px; margin: 0 16px 8px; padding: 8px 8px 8px 16px; border-radius: var(--r-md); background: var(--md-tertiary-container); color: var(--md-on-tertiary-container); font-size: 13px; }
.canvas { flex: 1; overflow: auto; background: var(--md-surface-container); padding: 24px 12px 48px; border-top: 1px solid var(--md-outline-variant); }
.page { max-width: 816px; min-height: 1056px; margin: 0 auto; background: #fff; color: #1f1f1f; border: 1px solid var(--md-outline-variant); box-shadow: 0 1px 3px rgba(60,64,67,.25); padding: 72px clamp(20px, 8vw, 96px); border-radius: 4px; }
.doc { outline: none; min-height: 800px; font: 400 15px/1.7 var(--font); word-break: break-word; }
.doc:empty::before { content: attr(data-ph); color: #8a8a8a; }
.doc :deep(h1) { font: 400 30px/1.3 var(--font); margin: 20px 0 6px; } .doc :deep(h2) { font: 400 24px/1.3 var(--font); margin: 18px 0 6px; } .doc :deep(h3) { font: 500 18px/1.4 var(--font); margin: 16px 0 4px; }
.doc :deep(p), .doc :deep(div) { margin: 0; } .doc :deep(blockquote) { margin: 8px 0; padding-inline-start: 16px; border-inline-start: 3px solid #c4c7c5; color: #444; }
.doc :deep(a) { color: #0b57d0; text-decoration: underline; } .doc :deep(code), .doc :deep(pre) { font-family: ui-monospace, Menlo, Consolas, monospace; background: #f1f3f4; border-radius: 4px; }
.doc :deep(.ta-c) { text-align: center; } .doc :deep(.ta-r) { text-align: right; } .doc :deep(.ta-j) { text-align: justify; }
.doc :deep(ul[data-check]) { list-style: none; padding-inline-start: 4px; }
.doc :deep(ul[data-check] > li) { position: relative; padding-inline-start: 30px; min-height: 26px; }
.doc :deep(ul[data-check] > li)::before { content: ''; position: absolute; inset-inline-start: 4px; top: 6px; width: 15px; height: 15px; border: 2px solid #5f6368; border-radius: 3px; cursor: pointer; }
.doc :deep(ul[data-check] > li[data-done])::before { background: #0b57d0; border-color: #0b57d0; background-image: url("data:image/svg+xml;utf8,<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'><path fill='white' d='M9 16.2 4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4z'/></svg>"); background-size: 100%; }
.doc :deep(ul[data-check] > li[data-done]) { text-decoration: line-through; color: #80868b; }
.gone { flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 12px; color: var(--md-on-surface-variant); }
.url { width: 100%; height: 48px; padding: 0 16px; border-radius: var(--r-sm); border: 1px solid var(--md-outline); background: transparent; font: 16px var(--font); color: inherit; }
@media (max-width: 839px) { .page { padding: 28px 18px; min-height: 0; border-radius: 0; border-inline: 0; } .canvas { padding: 0 0 48px; } .status { font-size: 0; gap: 0; } .tb { border-radius: var(--r-lg); } }
</style>
