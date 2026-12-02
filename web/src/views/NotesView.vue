<script setup>
import { onMounted, onBeforeUnmount, computed } from 'vue'
import { useRouter } from 'vue-router'
import { ref } from 'vue'
import Icon from '../components/Icon.vue'
import ContextMenu from '../components/ContextMenu.vue'
import Dialog from '../components/Dialog.vue'
import { useNotes } from '../stores/notes'
import { onChange } from '../lib/ws'
import { newId } from '../lib/notefmt'
import { t } from '../lib/i18n'
const notes = useNotes(); const router = useRouter()
let off, timer
onMounted(() => { notes.load(notes.ready); off = onChange((m) => { if (String(m.path || '').startsWith('/Notes')) { clearTimeout(timer); timer = setTimeout(() => notes.load(true), 400) } }) })
onBeforeUnmount(() => { off && off(); clearTimeout(timer) })
const groups = computed(() => {
  const pinned = notes.shown.filter((n) => n.pinned), rest = notes.shown.filter((n) => !n.pinned)
  return [pinned.length ? { label: t('notes.pinned'), items: pinned } : null, { label: pinned.length ? t('notes.others') : t('notes.recent'), items: rest }].filter((g) => g && g.items.length)
})
const when = (ms) => new Date(ms).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: new Date(ms).getFullYear() === new Date().getFullYear() ? undefined : 'numeric' })
const menu = ref(null); const confirmDel = ref(null)
function openMenu(e, n) {
  e.preventDefault(); e.stopPropagation()
  const r = e.currentTarget.getBoundingClientRect(); const x = e.clientX || r.left, y = e.clientY || r.bottom
  menu.value = { x, y, note: n, items: [
    { id: 'open', icon: 'material-symbols:open-in-new', label: t('notes.open') },
    { id: 'pin', icon: 'material-symbols:push-pin-outline', label: n.pinned ? t('notes.unpin') : t('notes.pin') },
    { id: 'copy', icon: 'material-symbols:content-copy-outline', label: t('notes.copy') },
    { sep: true },
    { id: 'dltxt', icon: 'material-symbols:download', label: t('notes.dlText') },
    { id: 'dlhtml', icon: 'material-symbols:code', label: t('notes.dlHtml') },
    { sep: true },
    { id: 'trash', icon: 'material-symbols:delete-outline', label: t('action.delete'), danger: true },
  ] }
}
const safeName = (s) => (s || t('notes.untitled')).replace(/[\\/:*?"<>|\u0000-\u001f]/g, '_').slice(0, 80)
function save(name, mime, body) { const a = document.createElement('a'); const u = URL.createObjectURL(new Blob([body], { type: mime })); a.href = u; a.download = name; a.click(); setTimeout(() => URL.revokeObjectURL(u), 4000) }
async function pickMenu(id) {
  const n = menu.value.note; menu.value = null
  try {
    if (id === 'open') router.push(`/notes/${n.id}`)
    else if (id === 'pin') await notes.setPinned(n, !n.pinned)
    else if (id === 'copy') await notes.copy(n)
    else if (id === 'dltxt') save(safeName(n.title) + '.txt', 'text/plain;charset=utf-8', (n.title ? n.title + '\n\n' : '') + n.text)
    else if (id === 'dlhtml') save(safeName(n.title) + '.html', 'text/html;charset=utf-8', `<!doctype html><meta charset="utf-8"><title>${(n.title || '').replace(/[<>&]/g, '')}</title><body style="font:16px/1.6 system-ui;max-width:48rem;margin:2rem auto"><h1>${(n.title || '').replace(/[<>&]/g, '')}</h1>${n.html}`)
    else if (id === 'trash') confirmDel.value = n
  } catch (e) { notes.error = e.message }
}
async function reallyDelete() { const n = confirmDel.value; confirmDel.value = null; try { await notes.trash(n.id) } catch (e) { notes.error = e.message } }
const create = () => router.push(`/notes/${newId()}?new=1`)
</script>
<template>
  <div class="notes-home">
    <section class="start" aria-label="new note">
      <div class="start-in">
        <span class="start-h">{{ t('notes.start') }}</span>
        <button class="blank" @click="create"><span class="plus"><Icon name="material-symbols:add" :size="44" /></span><span>{{ t('notes.blank') }}</span></button>
      </div>
    </section>
    <div class="body">
      <p v-if="notes.error" class="err-text" role="alert">{{ notes.error }}</p>
      <div v-else-if="!notes.loading && !notes.shown.length" class="empty">
        <Icon name="material-symbols:sticky-note-2-outline" :size="72" />
        <h2>{{ notes.query ? t('notes.nomatch') : t('notes.empty') }}</h2>
        <p class="muted">{{ notes.query ? '' : t('notes.empty.hint') }}</p>
      </div>
      <template v-for="g in groups" :key="g.label">
        <h3 class="grp">{{ g.label }}</h3>
        <ul class="grid">
          <li v-for="n in g.items" :key="n.id">
            <router-link :to="`/notes/${n.id}`" class="card" @contextmenu="openMenu($event, n)">
              <div class="paper"><b v-if="n.title" class="ct">{{ n.title }}</b><span class="cx">{{ n.text }}</span></div>
              <div class="meta row"><Icon name="material-symbols:sticky-note-2" :size="18" /><span class="grow ellipsis">{{ n.title || t('notes.untitled') }}</span><Icon v-if="n.pinned" name="material-symbols:push-pin" :size="16" /><button class="icon-btn more" :aria-label="t('notes.more')" aria-haspopup="menu" @click.prevent.stop="openMenu($event, n)"><Icon name="material-symbols:more-vert" :size="20" /></button></div>
              <div class="muted when">{{ when(n.updated) }}</div>
            </router-link>
          </li>
        </ul>
      </template>
    </div>
    <ContextMenu v-if="menu" v-bind="menu" @close="menu = null" @pick="pickMenu" />
    <Dialog v-if="confirmDel" :title="t('notes.deleteTitle')" @close="confirmDel = null">
      <p>{{ confirmDel.title || t('notes.untitled') }}</p>
      <template #actions><button class="btn" @click="confirmDel = null">{{ t('action.cancel') }}</button><button class="btn filled danger" @click="reallyDelete">{{ t('action.delete') }}</button></template>
    </Dialog>
  </div>
</template>
<style scoped>
.notes-home { height: 100%; overflow: auto; --card-paper: var(--md-surface-container-lowest, #fff); } :root[data-theme="dark"] .notes-home { --card-paper: var(--md-surface-container-high); }
.more { margin-inline-start: auto; width: 32px; height: 32px; opacity: 0; transition: opacity .15s; } .card:hover .more, .card:focus-within .more, .more:focus-visible { opacity: 1; } @media (hover: none) { .more { opacity: 1; } }
.start { background: var(--md-surface-container-low); border-bottom: 1px solid var(--md-outline-variant); padding: 16px 24px 24px; } .start-in { max-width: 1000px; margin: 0 auto; display: flex; flex-direction: column; gap: 12px; }
.start-h { font: 500 16px/24px var(--font); }
.blank { width: 140px; display: flex; flex-direction: column; gap: 8px; align-items: flex-start; background: none; border: 0; padding: 0; cursor: pointer; font: 500 14px var(--font); }
.plus { width: 140px; height: 180px; display: grid; place-items: center; background: var(--card-paper); color: var(--md-primary); border: 1px solid var(--md-outline-variant); border-radius: var(--r-md); transition: border-color .15s, box-shadow .15s; }
.blank:hover .plus { border-color: var(--md-primary); box-shadow: 0 1px 6px rgba(0,0,0,.15); }
.body { max-width: 1000px; margin: 0 auto; padding: 16px 24px 48px; }
.grp { margin: 16px 0 12px; font: 500 14px/20px var(--font); color: var(--md-on-surface-variant); }
.grid { list-style: none; margin: 0; padding: 0; display: grid; grid-template-columns: repeat(auto-fill, minmax(160px, 1fr)); gap: 20px 16px; }
.card { display: flex; flex-direction: column; gap: 8px; color: inherit; border-radius: var(--r-md); }
.paper { height: 200px; overflow: hidden; background: var(--card-paper); color: var(--md-on-surface); border: 1px solid var(--md-outline-variant); border-radius: var(--r-md); padding: 14px 14px 0; display: flex; flex-direction: column; gap: 6px; font-size: 11px; line-height: 15px; transition: border-color .15s, box-shadow .15s; position: relative; }
.paper::after { content: ''; position: absolute; inset: auto 0 0 0; height: 36px; background: linear-gradient(transparent, var(--card-paper)); }
.card:hover .paper, .card:focus-visible .paper { border-color: var(--md-primary); box-shadow: 0 1px 6px rgba(0,0,0,.18); }
.ct { font-size: 13px; line-height: 17px; display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical; overflow: hidden; } .cx { white-space: pre-line; overflow: hidden; word-break: break-word; }
.meta { gap: 4px; font-weight: 500; color: var(--md-primary); min-height: 32px; } .meta span { color: var(--md-on-surface); } .when { font-size: 12px; margin-top: -4px; padding-inline-start: 26px; }
.empty { display: flex; flex-direction: column; align-items: center; gap: 8px; padding: 64px 0; color: var(--md-on-surface-variant); }
</style>
