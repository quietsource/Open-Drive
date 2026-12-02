<script setup>
import { ref, computed, watch, onMounted, onBeforeUnmount, nextTick } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Icon from '../components/Icon.vue'
import Dialog from '../components/Dialog.vue'
import VirtualList from '../components/VirtualList.vue'
import Breadcrumbs from '../components/Breadcrumbs.vue'
import ContextMenu from '../components/ContextMenu.vue'
import DetailsPane from '../components/DetailsPane.vue'
import PreviewDialog from '../components/PreviewDialog.vue'
import { useFiles } from '../stores/files'
import { useUi } from '../stores/ui'
import { useAuth } from '../stores/auth'
import { useUploads, filesFromDrop } from '../stores/uploads'
import { onChange } from '../lib/ws'
import { post, fileUrl, zipUrl, encodePath, ApiError } from '../lib/api'
import { t } from '../lib/i18n'
import { bytes, when, kindIcon, previewKind, joinPath, parentOf } from '../lib/format'

const route = useRoute(); const router = useRouter()
const fs = useFiles(); const ui = useUi(); const auth = useAuth(); const up = useUploads()
const owner = computed(() => Number(route.query.as) || 0)
const auditing = computed(() => route.query.audit === '1' && !!owner.value)       // administrator browsing someone else's files: read-only
const who = computed(() => String(route.query.who || ''))
const path = computed(() => '/' + [].concat(route.params.path || []).filter(Boolean).join('/'))
const list = ref(null); const fileIn = ref(null); const dirIn = ref(null)
const menu = ref(null); const dlg = ref(null); const preview = ref(-1); const dragOver = ref(false); const active = ref(null)
const writable = computed(() => auth.canWrite && !auditing.value && (!owner.value || fs.node?.perm !== 'read'))
const items = computed(() => fs.sorted)
const grid = computed(() => ui.view === 'grid')
const selectedNodes = computed(() => fs.selectedNodes)
const rootLabel = computed(() => (auditing.value ? who.value : owner.value ? t('nav.shared') : t('nav.files')))

watch([path, owner], () => fs.load(path.value, owner.value), { immediate: true })
const offChange = onChange((m) => {
  const mine = auth.user.id
  if ((owner.value || mine) !== m.owner) return
  const dirOf = (p) => parentOf(p)
  if (dirOf(m.path) === path.value || m.path === path.value || (m.aux && dirOf(m.aux) === path.value) || m.op === 'restore') { clearTimeout(reload.t); reload.t = setTimeout(() => fs.load(path.value, owner.value, true), 250) }
})
const reload = {}
const offUp = up.onDone((it) => { if (it.status === 'done' && parentOf(it.path) === path.value) { clearTimeout(reload.u); reload.u = setTimeout(() => fs.load(path.value, owner.value, true), 300) } })
onBeforeUnmount(() => { offChange(); offUp() })

const go = (p) => router.push({ name: 'files', params: { path: p.split('/').filter(Boolean) }, query: owner.value ? { as: owner.value, ...(auditing.value ? { audit: '1', who: who.value } : {}) } : {} })
function open(n) { if (n.kind === 'dir') go(n.path); else { const k = items.value.filter((x) => x.kind !== 'dir'); preview.value = k.findIndex((x) => x.path === n.path) } }
const previewItems = computed(() => items.value.filter((x) => x.kind !== 'dir'))

// ---- selection & keyboard ----
function click(e, n) {
  active.value = n.path
  if (e.shiftKey) fs.select(n.path, { range: true }); else if (e.ctrlKey || e.metaKey) fs.select(n.path, { toggle: true }); else fs.select(n.path)
}
function move(delta, e) {
  if (!items.value.length) return
  let i = items.value.findIndex((x) => x.path === active.value)
  const cols = grid.value ? list.value?.cols || 1 : 1
  i = i < 0 ? 0 : Math.max(0, Math.min(items.value.length - 1, i + delta * (Math.abs(delta) === 1 ? 1 : 1)))
  const n = items.value[i]; active.value = n.path
  if (e.shiftKey) fs.select(n.path, { range: true }); else fs.select(n.path)
  list.value?.scrollToIndex(i)
  nextTick(() => document.getElementById('row-' + i)?.focus({ preventScroll: true }))
}
function onKey(e) {
  if (dlg.value || preview.value >= 0 || e.target.closest('input,textarea,select')) return
  const cols = grid.value ? list.value?.cols || 1 : 1
  const k = e.key
  if (k === 'ArrowDown') { move(cols, e); e.preventDefault() }
  else if (k === 'ArrowUp') { move(-cols, e); e.preventDefault() }
  else if (grid.value && k === 'ArrowRight') { move(1, e); e.preventDefault() }
  else if (grid.value && k === 'ArrowLeft') { move(-1, e); e.preventDefault() }
  else if (k === 'Enter') { const n = items.value.find((x) => x.path === active.value); if (n) open(n) }
  else if (k === 'Delete' && writable.value) trashSel()
  else if (k === 'F2' && writable.value && selectedNodes.value.length === 1) dlg.value = { kind: 'rename', node: selectedNodes.value[0], value: selectedNodes.value[0].name }
  else if (k === 'Backspace' && path.value !== '/') go(parentOf(path.value))
  else if ((e.ctrlKey || e.metaKey) && k.toLowerCase() === 'a') { fs.selectAll(); e.preventDefault() }
  else if (k === 'Escape') fs.clearSelection()
  else if (k === ' ' && active.value) { const n = items.value.find((x) => x.path === active.value); if (n && n.kind !== 'dir') open(n); e.preventDefault() }
}
onMounted(() => addEventListener('keydown', onKey)); onBeforeUnmount(() => removeEventListener('keydown', onKey))

// ---- context menu ----
function ctx(e, n) {
  e.preventDefault()
  if (n && !fs.selected.has(n.path)) { fs.select(n.path); active.value = n.path }
  const one = selectedNodes.value.length === 1 ? selectedNodes.value[0] : null
  const w = writable.value
  const it = []
  if (n) {
    if (one) it.push({ id: 'open', icon: 'material-symbols:open-in-new', label: t('action.open') })
    it.push({ id: 'download', icon: 'material-symbols:download', label: isZip(selectedNodes.value) ? t('action.downloadZip') : t('action.download') })
    if (one) it.push({ id: 'details', icon: 'material-symbols:info', label: t('action.details') })
    if (w) { it.push({ sep: true }); if (one) it.push({ id: 'rename', icon: 'material-symbols:edit', label: t('action.rename'), key: 'F2' }); it.push({ id: 'move', icon: 'material-symbols:drive-file-move', label: t('action.move') }, { id: 'copy', icon: 'material-symbols:content-copy', label: t('action.copy') })
      if (one && !owner.value) it.push({ id: 'share', icon: 'material-symbols:person-add', label: t('action.share') })
      it.push({ sep: true }, { id: 'trash', icon: 'material-symbols:delete', label: t('action.delete'), key: 'Del', danger: true }) }
  } else if (path.value !== '/') { it.push({ id: 'downloadHere', icon: 'material-symbols:download', label: t('action.downloadFolderZip') }); if (w) it.push({ sep: true }, { id: 'upload', icon: 'material-symbols:upload-file', label: t('files.upload') }, { id: 'folder', icon: 'material-symbols:create-new-folder', label: t('files.newFolder') }) }
  else if (w) it.push({ id: 'upload', icon: 'material-symbols:upload-file', label: t('files.upload') }, { id: 'folder', icon: 'material-symbols:create-new-folder', label: t('files.newFolder') })
  menu.value = { x: e.clientX, y: e.clientY, items: it }
}
function newMenu(e) {
  const r = e.currentTarget.getBoundingClientRect()
  menu.value = { x: r.left, y: r.top - 150, items: [{ id: 'upload', icon: 'material-symbols:upload-file', label: t('files.upload') }, { id: 'uploaddir', icon: 'material-symbols:drive-folder-upload', label: t('files.uploadFolder') }, { id: 'folder', icon: 'material-symbols:create-new-folder', label: t('files.newFolder') }] }
}
const isZip = (ns) => ns.length > 1 || ns.some((n) => n.kind === 'dir')
/** One file downloads as itself; folders and multi-selections download as a single .zip. */
function download(ns) {
  const a = document.createElement('a')
  if (isZip(ns)) a.href = zipUrl(ns.map((n) => n.path), owner.value)
  else { a.href = fileUrl(ns[0].path, owner.value, 'download=1'); a.download = ns[0].name }
  a.click()
}
async function pick(id) {
  menu.value = null
  const one = selectedNodes.value[0]
  switch (id) {
    case 'open': open(one); break
    case 'download': download(selectedNodes.value); break
    case 'downloadHere': { const a = document.createElement('a'); a.href = zipUrl([path.value], owner.value); a.click(); break }
    case 'details': if (!ui.detailsOpen) ui.toggleDetails(); break
    case 'rename': dlg.value = { kind: 'rename', node: one, value: one.name }; break
    case 'move': dlg.value = { kind: 'move', node: one, nodes: selectedNodes.value, value: path.value }; break
    case 'copy': dlg.value = { kind: 'copy', node: one, nodes: selectedNodes.value, value: path.value }; break
    case 'share': dlg.value = { kind: 'share', node: one, email: '', perm: 'read', error: '' }; break
    case 'trash': trashSel(); break
    case 'upload': fileIn.value.click(); break
    case 'uploaddir': dirIn.value.click(); break
    case 'folder': dlg.value = { kind: 'folder', value: '' }; break
  }
}
async function trashSel() { try { await fs.trash(selectedNodes.value); ui.toast(t('toast.trashed')) } catch (e) { ui.toast(e.message, 'error') } }
async function submit() {
  const d = dlg.value
  try {
    if (d.kind === 'rename') await fs.rename(d.node, d.value.trim())
    else if (d.kind === 'folder') { await fs.mkdir(d.value.trim()); ui.toast(t('toast.created')) }
    else if (d.kind === 'move' || d.kind === 'copy') { for (const n of d.nodes) await fs.move(n, joinPath(d.value.replace(/\/+$/, '') || '/', n.name).replace('//', '/'), d.kind === 'copy'); ui.toast(t(d.kind === 'move' ? 'toast.moved' : 'toast.copied')) }
    else if (d.kind === 'share') { await post('/api/v1/share', { path: d.node.path, email: d.email.trim(), perm: d.perm }); ui.toast(t('toast.shared')) }
    dlg.value = null
  } catch (e) { d.error = e.message }
}

// ---- upload & drag-drop ----
const pickFiles = (e) => { up.add([...e.target.files], path.value, owner.value); e.target.value = '' }
async function dropOn(e, dir = path.value) {
  dragOver.value = false
  if (e.dataTransfer.types.includes('application/x-od-move')) {
    const paths = JSON.parse(e.dataTransfer.getData('application/x-od-move'))
    for (const p of paths) { const n = fs.entries.find((x) => x.path === p); if (n && n.path !== dir && !dir.startsWith(n.path + '/')) { try { await fs.move(n, joinPath(dir, n.name)) } catch (err) { ui.toast(err.message, 'error') } } }
    return
  }
  if (!writable.value) return
  up.add(await filesFromDrop(e.dataTransfer), dir, owner.value)
}
function dragStart(e, n) {
  if (!fs.selected.has(n.path)) fs.select(n.path)
  e.dataTransfer.setData('application/x-od-move', JSON.stringify([...fs.selected])); e.dataTransfer.effectAllowed = 'move'
}
const isFileDrag = (e) => e.dataTransfer.types.includes('Files')
function sortLabel(k) { return fs.sortKey === k ? (fs.sortDir > 0 ? 'material-symbols:arrow-upward' : 'material-symbols:arrow-downward') : '' }
const emptyMsg = computed(() => fs.error === 'offline' ? t('common.offline') : fs.error || t('files.empty'))
</script>

<template>
  <div class="files" @dragenter.prevent="isFileDrag($event) && (dragOver = true)" @dragover.prevent @dragleave.self="dragOver = false" @drop.prevent="dropOn($event)">
    <section class="col-main">
      <div v-if="auditing" class="audit-banner" role="status"><Icon name="material-symbols:visibility" :size="20" /><span class="grow">{{ t('audit.banner', { email: who }) }}</span><router-link class="btn sm" to="/audit">{{ t('audit.back') }}</router-link></div>
      <header class="top">
        <Breadcrumbs :path="path" :root="rootLabel" @go="go" @drop="(e, p) => dropOn(e, p)" />
        <div class="grow" />
        <template v-if="selectedNodes.length">
          <span class="muted">{{ t('files.selected', { n: selectedNodes.length }) }}</span>
          <button class="icon-btn" :aria-label="isZip(selectedNodes) ? t('action.downloadZip') : t('action.download')" :title="isZip(selectedNodes) ? t('action.downloadZip') : t('action.download')" @click="pick('download')"><Icon name="material-symbols:download" /></button>
          <template v-if="writable">
            <button v-if="selectedNodes.length === 1 && !owner" class="icon-btn" :aria-label="t('action.share')" @click="pick('share')"><Icon name="material-symbols:person-add" /></button>
            <button class="icon-btn" :aria-label="t('action.move')" @click="pick('move')"><Icon name="material-symbols:drive-file-move" /></button>
            <button class="icon-btn" :aria-label="t('action.delete')" @click="pick('trash')"><Icon name="material-symbols:delete" /></button>
          </template>
        </template>
        <button class="icon-btn" :class="{ on: !grid }" :aria-label="t('files.view.list')" :aria-pressed="!grid" @click="ui.setView('list')"><Icon name="material-symbols:view-list" /></button>
        <button class="icon-btn" :class="{ on: grid }" :aria-label="t('files.view.grid')" :aria-pressed="grid" @click="ui.setView('grid')"><Icon name="material-symbols:grid-view" /></button>
        <button class="icon-btn" :class="{ on: ui.detailsOpen }" :aria-label="t('action.details')" :aria-pressed="ui.detailsOpen" @click="ui.toggleDetails()"><Icon name="material-symbols:info" /></button>
      </header>
      <div v-if="!grid" class="head" role="row">
        <button class="h name" @click="fs.sortBy('name')">{{ t('files.name') }}<Icon v-if="sortLabel('name')" :name="sortLabel('name')" :size="16" /></button>
        <button class="h size" @click="fs.sortBy('size')">{{ t('files.size') }}<Icon v-if="sortLabel('size')" :name="sortLabel('size')" :size="16" /></button>
        <button class="h mod" @click="fs.sortBy('mtime')">{{ t('files.modified') }}<Icon v-if="sortLabel('mtime')" :name="sortLabel('mtime')" :size="16" /></button>
      </div>
      <div class="body" @contextmenu="ctx($event, null)" @click.self="fs.clearSelection()">
        <div v-if="fs.loading && !items.length" class="empty muted">{{ t('common.loading') }}</div>
        <div v-else-if="!items.length" class="empty">
          <Icon :name="fs.error === 'offline' ? 'material-symbols:cloud-off' : 'material-symbols:folder-open'" :size="72" />
          <h2>{{ emptyMsg }}</h2><p v-if="!fs.error" class="muted">{{ t('files.empty.hint') }}</p>
        </div>
        <VirtualList v-else ref="list" :items="items" :row-height="52" :cell-width="grid ? 190 : 0" :cell-height="grid ? 178 : 0" :key-fn="(n) => n.path" role="listbox" :aria-label="path" aria-multiselectable="true">
          <template #default="{ item: n, index: i }">
            <div :id="'row-' + i" class="item" :class="{ sel: fs.selected.has(n.path), grid, act: active === n.path }" role="option" :aria-selected="fs.selected.has(n.path)" tabindex="0"
                 draggable="true" @dragstart="dragStart($event, n)" @dragover.prevent="n.kind === 'dir' && ($event.currentTarget.classList.add('drop'))" @dragleave="$event.currentTarget.classList.remove('drop')"
                 @drop.prevent.stop="$event.currentTarget.classList.remove('drop'); n.kind === 'dir' ? dropOn($event, n.path) : dropOn($event)"
                 @click="click($event, n)" @dblclick="open(n)" @contextmenu.stop="ctx($event, n)" @focus="active = n.path">
              <template v-if="!grid">
                <span class="name"><Icon :name="kindIcon(n)" :class="n.kind === 'dir' ? 'dir' : ''" /><span class="ellipsis">{{ n.name }}</span></span>
                <span class="size muted">{{ n.kind === 'dir' ? '' : bytes(n.size) }}</span><span class="mod muted">{{ when(n.mtime) }}</span>
              </template>
              <template v-else>
                <div class="thumb"><img v-if="previewKind(n) === 'image'" :src="fileUrl(n.path, owner)" loading="lazy" alt="" /><Icon v-else :name="kindIcon(n)" :size="56" :class="n.kind === 'dir' ? 'dir' : ''" /></div>
                <div class="gname ellipsis" :title="n.name">{{ n.name }}</div>
              </template>
            </div>
          </template>
        </VirtualList>
        <div v-if="dragOver && writable" class="dropzone"><Icon name="material-symbols:upload" :size="48" /><h2>{{ t('files.dropHere', { name: path === '/' ? rootLabel : path.split('/').pop() }) }}</h2></div>
      </div>
      <footer class="foot muted">{{ t('files.items', { n: items.length }) }}<span v-if="fs.offline"> · {{ t('common.offline') }}</span></footer>
      <button v-if="writable" class="fab" @click="newMenu"><Icon name="material-symbols:add" />{{ t('files.new') }}</button>
    </section>
    <DetailsPane v-if="ui.detailsOpen" :nodes="selectedNodes" :owner="owner" :dir="fs.node" @close="ui.toggleDetails()" @restored="fs.load(path, owner, true)" />
    <input ref="fileIn" type="file" multiple hidden @change="pickFiles" />
    <input ref="dirIn" type="file" webkitdirectory hidden @change="pickFiles" />
    <ContextMenu v-if="menu" v-bind="menu" @close="menu = null" @pick="pick" />
    <PreviewDialog v-if="preview >= 0" :items="previewItems" :index="preview" :owner="owner" @close="preview = -1" @nav="(d) => (preview = Math.max(0, Math.min(previewItems.length - 1, preview + d)))" />
    <Dialog v-if="dlg" :title="dlg.kind === 'rename' ? t('action.rename') : dlg.kind === 'folder' ? t('files.newFolder') : dlg.kind === 'move' ? t('action.move') : dlg.kind === 'copy' ? t('action.copy') : t('action.share')" @close="dlg = null">
      <form class="col" @submit.prevent="submit" id="dlgform">
        <label v-if="dlg.kind === 'rename' || dlg.kind === 'folder'" class="field"><input v-model="dlg.value" autofocus required placeholder=" " /><label>{{ dlg.kind === 'folder' ? t('files.folderName') : t('files.name') }}</label></label>
        <label v-else-if="dlg.kind === 'move' || dlg.kind === 'copy'" class="field"><input v-model="dlg.value" autofocus required class="mono" placeholder=" " /><label>{{ t('dialog.moveTo') }}</label></label>
        <template v-else-if="dlg.kind === 'share'">
          <label class="field"><input v-model="dlg.email" type="email" autofocus required placeholder=" " /><label>{{ t('dialog.shareWith') }}</label></label>
          <label class="field"><select v-model="dlg.perm"><option value="read">{{ t('perm.read') }}</option><option value="write">{{ t('perm.write') }}</option></select><label>{{ t('dialog.permission') }}</label></label>
        </template>
        <p v-if="dlg.error" class="err-text" role="alert">{{ dlg.error }}</p>
      </form>
      <template #actions><button class="btn" @click="dlg = null">{{ t('action.cancel') }}</button><button class="btn filled" form="dlgform" type="submit">{{ dlg.kind === 'folder' ? t('action.create') : t('action.confirm') }}</button></template>
    </Dialog>
  </div>
</template>

<style scoped>
.files { display: flex; height: 100%; } .col-main { flex: 1; min-width: 0; display: flex; flex-direction: column; position: relative; }
.audit-banner { display: flex; align-items: center; gap: 12px; margin: 12px 16px 0; padding: 10px 16px; border-radius: 16px; background: var(--md-tertiary-container); color: var(--md-on-tertiary-container); font-weight: 500; }
.top { display: flex; align-items: center; gap: 4px; padding: 12px 16px 8px; min-height: 64px; }
.head, .item:not(.grid) { display: grid; grid-template-columns: minmax(0, 1fr) 110px 150px; align-items: center; column-gap: 16px; padding-inline: 24px; }
.head { height: 40px; border-bottom: 1px solid var(--md-outline-variant); }
.h { display: flex; align-items: center; gap: 4px; background: transparent; border: 0; cursor: pointer; font-weight: 500; color: var(--md-on-surface-variant); padding: 8px 0; text-align: start; } .h.size, .size { justify-content: flex-end; text-align: end; }
.body { flex: 1; min-height: 0; position: relative; }
.item { height: 100%; cursor: default; user-select: none; outline-offset: -2px; border-radius: var(--r-sm); } .item:hover { background: color-mix(in srgb, var(--md-on-surface) 5%, transparent); }
.item.sel { background: var(--md-secondary-container); color: var(--md-on-secondary-container); } .item.drop { outline: 2px dashed var(--md-primary); background: var(--md-primary-container); }
.name { display: flex; align-items: center; gap: 16px; min-width: 0; } .dir { color: var(--md-primary); }
.item.grid { display: flex; flex-direction: column; margin: 6px; height: calc(100% - 12px); border: 1px solid var(--md-outline-variant); border-radius: var(--r-lg); overflow: hidden; }
.thumb { flex: 1; min-height: 0; display: grid; place-items: center; background: var(--md-surface-container); } .thumb img { width: 100%; height: 100%; object-fit: cover; } .thumb .ico { color: var(--md-on-surface-variant); } .thumb .dir { color: var(--md-primary); }
.gname { padding: 10px 12px; font-weight: 500; }
.empty { position: absolute; inset: 0; display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 8px; color: var(--md-on-surface-variant); }
.dropzone { position: absolute; inset: 8px; border: 2px dashed var(--md-primary); border-radius: var(--r-lg); background: color-mix(in srgb, var(--md-primary-container) 85%, transparent); display: flex; flex-direction: column; align-items: center; justify-content: center; gap: 8px; pointer-events: none; z-index: 5; color: var(--md-on-primary-container); }
.foot { padding: 6px 24px; font-size: 12px; border-top: 1px solid var(--md-outline-variant); }
.fab { position: absolute; inset-block-end: 40px; inset-inline-end: 24px; z-index: 6; }
@media (max-width: 700px) { .head, .item:not(.grid) { grid-template-columns: minmax(0, 1fr) 80px; } .mod { display: none; } .h.mod { display: none; } }
</style>
