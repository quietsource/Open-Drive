<script setup>
import { ref, computed, onMounted, onBeforeUnmount, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Icon from '../components/Icon.vue'
import { useMedia } from '../stores/media'
import { get, post, fileUrl } from '../lib/api'
import { bytes } from '../lib/format'
import { onChange } from '../lib/ws'

const media = useMedia()
const route = useRoute()
const router = useRouter()

const fileInput = ref(null)
const dragOver = ref(false)
const activeShow = ref(null)
const playing = ref(null)
const playConverted = ref(false)
const playError = ref('')
const convertState = ref('none')
const videoEl = ref(null)
const lightbox = ref(null)
const audioEl = ref(null)

let saveTimer = null
let convTimer = null
let offWs = null

const tab = computed(() => route.query.tab || 'home')
watch(tab, () => { activeShow.value = null })

onMounted(() => {
  media.load()
  offWs = onChange(() => media.load().catch(() => {}))
})
onBeforeUnmount(() => {
  clearInterval(saveTimer)
  clearInterval(convTimer)
  if (offWs) offWs()
})

function pct(item) {
  const s = media.stateOf(item.path)
  if (!s.dur) return s.watched ? 100 : 0
  return Math.min(100, Math.round((s.pos / s.dur) * 100))
}

function fmtTime(sec) {
  if (!sec || sec < 0) return '0:00'
  const h = Math.floor(sec / 3600)
  const m = Math.floor((sec % 3600) / 60)
  const s = Math.floor(sec % 60)
  return h > 0 ? `${h}:${String(m).padStart(2, '0')}:${String(s).padStart(2, '0')}` : `${m}:${String(s).padStart(2, '0')}`
}

async function openVideo(item) {
  playing.value = item
  playConverted.value = false
  playError.value = ''
  convertState.value = 'none'
  try {
    const r = await get(`/api/v1/media/convert?path=${encodeURIComponent(item.path)}`)
    convertState.value = r.state || 'none'
    if (r.state === 'done') playConverted.value = true
  } catch { /* ignore */ }
}

function onVideoLoaded() {
  const el = videoEl.value
  if (!el || !playing.value) return
  const st = media.stateOf(playing.value.path)
  if (st.pos > 5 && !st.watched && (!el.duration || st.pos < el.duration - 15)) {
    el.currentTime = st.pos
  }
  clearInterval(saveTimer)
  saveTimer = setInterval(persistPlayback, 5000)
}

function persistPlayback() {
  const el = videoEl.value
  if (!el || !playing.value || !el.duration) return
  const pos = Math.floor(el.currentTime)
  const dur = Math.floor(el.duration)
  const watched = dur > 0 && pos / dur >= 0.92
  media.saveProgress(playing.value.path, { pos, dur, watched }).catch(() => {})
}

function closeVideo() {
  persistPlayback()
  clearInterval(saveTimer)
  clearInterval(convTimer)
  playing.value = null
}

function onVideoError() {
  playError.value = media.ffmpeg
    ? 'This browser cannot play this video format directly. Click "Convert for browser" below to make a playable MP4 copy.'
    : 'This browser cannot play this video format directly (install ffmpeg on the host to convert it).'
}

async function startConvert() {
  if (!playing.value) return
  try {
    const r = await post('/api/v1/media/convert', { path: playing.value.path })
    convertState.value = r.state || 'running'
    clearInterval(convTimer)
    convTimer = setInterval(async () => {
      if (!playing.value) { clearInterval(convTimer); return }
      const c = await get(`/api/v1/media/convert?path=${encodeURIComponent(playing.value.path)}`)
      convertState.value = c.state
      if (c.state === 'done') {
        clearInterval(convTimer)
        playError.value = ''
        playConverted.value = true
      } else if (c.state === 'error') {
        clearInterval(convTimer)
        playError.value = c.error || 'Conversion failed.'
      }
    }, 2500)
  } catch (e) {
    playError.value = e.message || 'Could not start conversion.'
  }
}

function toggleFav(item, e) {
  if (e) e.stopPropagation()
  const cur = media.stateOf(item.path)
  media.saveProgress(item.path, { fav: !cur.fav }).catch(() => {})
}

function toggleWatched(item, e) {
  if (e) e.stopPropagation()
  const cur = media.stateOf(item.path)
  media.saveProgress(item.path, { watched: !cur.watched, pos: cur.watched ? 0 : cur.pos }).catch(() => {})
}

function playTrack(track) {
  media.nowAudio = track
  setTimeout(() => { if (audioEl.value) { audioEl.value.load(); audioEl.value.play().catch(() => {}) } }, 50)
}

function stepTrack(delta) {
  if (!media.nowAudio || !media.music.length) return
  const idx = media.music.findIndex((t) => t.path === media.nowAudio.path)
  const next = media.music[(idx + delta + media.music.length) % media.music.length]
  if (next) playTrack(next)
}

function pickFiles() { fileInput.value?.click() }
function onPick(e) { media.uploadMedia(e.target.files); e.target.value = '' }
function onDrop(e) { dragOver.value = false; if (e.dataTransfer?.files?.length) media.uploadMedia(e.dataTransfer.files) }
</script>

<template>
  <div class="media-page" :class="{ drag: dragOver }" @dragover.prevent="dragOver = true" @dragleave.self="dragOver = false" @drop.prevent="onDrop">
    <input ref="fileInput" type="file" multiple accept="video/*,audio/*,image/*,.mkv,.avi,.srt,.vtt" class="sr" @change="onPick" />

    <div class="top">
      <div class="title-row">
        <button v-if="activeShow" class="icon-btn" @click="activeShow = null"><Icon name="material-symbols:arrow-back" /></button>
        <h2>{{ activeShow ? activeShow.name : tab === 'movies' ? 'Movies' : tab === 'shows' ? 'TV Shows' : tab === 'music' ? 'Music' : tab === 'photos' ? 'Photos' : 'Open Media' }}</h2>
      </div>
      <div class="actions">
        <button class="btn out" :disabled="media.loading" @click="media.load(true)">
          <Icon name="material-symbols:refresh" :size="18" /><span>Rescan</span>
        </button>
        <button class="btn fill" @click="pickFiles">
          <Icon name="material-symbols:upload" :size="18" /><span>Upload media</span>
        </button>
      </div>
    </div>

    <div class="body">
      <div v-if="media.loading && !media.items.length" class="empty muted">Scanning your Open Drive library…</div>

      <!-- Empty state -->
      <div v-else-if="!media.items.length" class="empty">
        <Icon name="material-symbols:movie" :size="48" />
        <h3>Your personal media library</h3>
        <p class="muted">Upload movies, TV shows, music, or photos here (saved to your <b>Media</b> folder in Open Drive) — or drop media anywhere in Open Drive and it appears here automatically.</p>
        <button class="btn fill" @click="pickFiles"><Icon name="material-symbols:upload" :size="18" /><span>Upload media</span></button>
      </div>

      <!-- Show detail view -->
      <div v-else-if="activeShow">
        <div v-for="[season, eps] in Array.from(activeShow.seasons.entries()).sort((a,b) => a[0]-b[0])" :key="season" class="sec">
          <h3>Season {{ season }}</h3>
          <div class="grid">
            <div v-for="ep in eps" :key="ep.path" class="card" @click="openVideo(ep)">
              <div class="thumb">
                <img v-if="media.ffmpeg" :src="media.thumbUrl(ep.path)" loading="lazy" alt="" @error="(e) => e.target.style.display='none'" />
                <div class="play-badge"><Icon name="material-symbols:play-arrow" :size="28" /></div>
                <span class="ep-tag">E{{ String(ep.episode).padStart(2, '0') }}</span>
                <div v-if="pct(ep) > 0" class="prog"><i :style="{ width: pct(ep) + '%' }" /></div>
              </div>
              <div class="meta">
                <b class="ellipsis">{{ ep.title }}</b>
                <span class="muted ellipsis">S{{ String(ep.season).padStart(2,'0') }}E{{ String(ep.episode).padStart(2,'0') }} · {{ bytes(ep.size) }}</span>
              </div>
            </div>
          </div>
        </div>
      </div>

      <!-- HOME TAB -->
      <template v-else-if="tab === 'home'">
        <div v-if="media.continueWatching.length" class="sec">
          <h3>Continue Watching</h3>
          <div class="grid">
            <div v-for="v in media.continueWatching" :key="v.path" class="card" @click="openVideo(v)">
              <div class="thumb">
                <img v-if="media.ffmpeg" :src="media.thumbUrl(v.path)" loading="lazy" alt="" @error="(e) => e.target.style.display='none'" />
                <div class="play-badge"><Icon name="material-symbols:play-arrow" :size="28" /></div>
                <div class="prog"><i :style="{ width: pct(v) + '%' }" /></div>
              </div>
              <div class="meta">
                <b class="ellipsis">{{ v.kind === 'episode' ? `${v.show} · S${v.season}E${v.episode}` : v.title }}</b>
                <span class="muted">{{ fmtTime(media.stateOf(v.path).pos) }} / {{ fmtTime(media.stateOf(v.path).dur) }}</span>
              </div>
            </div>
          </div>
        </div>

        <div v-if="media.recentlyAdded.length" class="sec">
          <h3>Recently Added</h3>
          <div class="grid">
            <div v-for="v in media.recentlyAdded" :key="v.path" class="card" @click="openVideo(v)">
              <div class="thumb">
                <img v-if="media.ffmpeg" :src="media.thumbUrl(v.path)" loading="lazy" alt="" @error="(e) => e.target.style.display='none'" />
                <div class="play-badge"><Icon name="material-symbols:play-arrow" :size="28" /></div>
                <div v-if="pct(v) > 0" class="prog"><i :style="{ width: pct(v) + '%' }" /></div>
              </div>
              <div class="meta">
                <b class="ellipsis">{{ v.kind === 'episode' ? `${v.show} S${v.season}E${v.episode}` : v.title }}</b>
                <span class="muted ellipsis">{{ v.year || bytes(v.size) }}</span>
              </div>
            </div>
          </div>
        </div>

        <div v-if="media.shows.length" class="sec">
          <div class="sec-head"><h3>TV Shows</h3><button class="txt" @click="router.push({ path: '/media', query: { tab: 'shows' } })">See all</button></div>
          <div class="grid">
            <div v-for="sh in media.shows.slice(0, 8)" :key="sh.name" class="card" @click="activeShow = sh">
              <div class="thumb">
                <img v-if="media.ffmpeg" :src="media.thumbUrl(sh.poster)" loading="lazy" alt="" @error="(e) => e.target.style.display='none'" />
                <div class="play-badge"><Icon name="material-symbols:tv" :size="26" /></div>
              </div>
              <div class="meta">
                <b class="ellipsis">{{ sh.name }}</b>
                <span class="muted">{{ sh.episodes.length }} episode{{ sh.episodes.length === 1 ? '' : 's' }}</span>
              </div>
            </div>
          </div>
        </div>

        <div v-if="media.music.length" class="sec">
          <div class="sec-head"><h3>Music</h3><button class="txt" @click="router.push({ path: '/media', query: { tab: 'music' } })">See all</button></div>
          <div class="tracks">
            <div v-for="tr in media.music.slice(0, 8)" :key="tr.path" class="track" :class="{ active: media.nowAudio?.path === tr.path }" @click="playTrack(tr)">
              <Icon name="material-symbols:music-note" :size="20" />
              <div class="tmeta"><b class="ellipsis">{{ tr.title }}</b><span class="muted ellipsis">{{ tr.artist }} · {{ tr.album }}</span></div>
              <span class="muted">{{ bytes(tr.size) }}</span>
            </div>
          </div>
        </div>
      </template>

      <!-- MOVIES TAB -->
      <div v-else-if="tab === 'movies'" class="grid">
        <div v-for="v in media.movies" :key="v.path" class="card" @click="openVideo(v)">
          <div class="thumb">
            <img v-if="media.ffmpeg" :src="media.thumbUrl(v.path)" loading="lazy" alt="" @error="(e) => e.target.style.display='none'" />
            <div class="play-badge"><Icon name="material-symbols:play-arrow" :size="28" /></div>
            <div v-if="pct(v) > 0" class="prog"><i :style="{ width: pct(v) + '%' }" /></div>
          </div>
          <div class="meta">
            <b class="ellipsis">{{ v.title }}</b>
            <span class="muted ellipsis">{{ v.year ? `${v.year} · ` : '' }}{{ bytes(v.size) }}</span>
          </div>
        </div>
      </div>

      <!-- TV SHOWS TAB -->
      <div v-else-if="tab === 'shows'" class="grid">
        <div v-for="sh in media.shows" :key="sh.name" class="card" @click="activeShow = sh">
          <div class="thumb">
            <img v-if="media.ffmpeg" :src="media.thumbUrl(sh.poster)" loading="lazy" alt="" @error="(e) => e.target.style.display='none'" />
            <div class="play-badge"><Icon name="material-symbols:tv" :size="26" /></div>
          </div>
          <div class="meta">
            <b class="ellipsis">{{ sh.name }}</b>
            <span class="muted">{{ sh.seasons.size }} season{{ sh.seasons.size === 1 ? '' : 's' }} · {{ sh.episodes.length }} episodes</span>
          </div>
        </div>
      </div>

      <!-- MUSIC TAB -->
      <div v-else-if="tab === 'music'" class="tracks">
        <div v-for="tr in media.music" :key="tr.path" class="track" :class="{ active: media.nowAudio?.path === tr.path }" @click="playTrack(tr)">
          <Icon name="material-symbols:music-note" :size="20" />
          <div class="tmeta"><b class="ellipsis">{{ tr.title }}</b><span class="muted ellipsis">{{ tr.artist }} · {{ tr.album }}</span></div>
          <span class="muted">{{ bytes(tr.size) }}</span>
        </div>
      </div>

      <!-- PHOTOS TAB -->
      <div v-else-if="tab === 'photos'" class="photo-grid">
        <div v-for="ph in media.photos" :key="ph.path" class="photo" @click="lightbox = ph">
          <img :src="media.ffmpeg ? media.thumbUrl(ph.path) : fileUrl(ph.path)" loading="lazy" :alt="ph.title" />
        </div>
      </div>
    </div>

    <!-- Persistent Music Player Bar -->
    <div v-if="media.nowAudio" class="audio-bar">
      <div class="abar-info">
        <Icon name="material-symbols:music-note" :size="22" />
        <div class="tmeta"><b class="ellipsis">{{ media.nowAudio.title }}</b><span class="muted ellipsis">{{ media.nowAudio.artist }} · {{ media.nowAudio.album }}</span></div>
      </div>
      <div class="abar-ctrl">
        <button class="icon-btn" @click="stepTrack(-1)"><Icon name="material-symbols:skip-previous" /></button>
        <audio ref="audioEl" :src="fileUrl(media.nowAudio.path)" controls autoplay @ended="stepTrack(1)" />
        <button class="icon-btn" @click="stepTrack(1)"><Icon name="material-symbols:skip-next" /></button>
        <button class="icon-btn" @click="media.nowAudio = null"><Icon name="material-symbols:close" /></button>
      </div>
    </div>

    <!-- Video Player Overlay -->
    <div v-if="playing" class="player-overlay" @keydown.esc="closeVideo">
      <div class="player-head">
        <div class="p-title">
          <button class="icon-btn" @click="closeVideo"><Icon name="material-symbols:arrow-back" /></button>
          <div>
            <b>{{ playing.kind === 'episode' ? `${playing.show} — S${String(playing.season).padStart(2,'0')}E${String(playing.episode).padStart(2,'0')} ${playing.title}` : playing.title }}</b>
            <div class="muted" style="font-size:12px">{{ playing.path }}</div>
          </div>
        </div>
        <div class="actions">
          <button class="icon-btn" :title="media.stateOf(playing.path).fav ? 'Remove favourite' : 'Favourite'" @click="toggleFav(playing)">
            <Icon :name="media.stateOf(playing.path).fav ? 'material-symbols:favorite' : 'material-symbols:favorite-outline'" />
          </button>
          <button class="btn out" @click="toggleWatched(playing)">
            {{ media.stateOf(playing.path).watched ? 'Mark unwatched' : 'Mark watched' }}
          </button>
        </div>
      </div>
      <div class="player-stage">
        <video ref="videoEl" :key="playing.path + ':' + playConverted" :src="media.streamUrl(playing.path, playConverted)" controls autoplay playsinline
               @loadedmetadata="onVideoLoaded" @pause="persistPlayback" @ended="persistPlayback" @error="onVideoError">
          <track v-for="s in media.subtitlesFor(playing)" :key="s.path" kind="subtitles" :label="s.name" :src="fileUrl(s.path)" />
        </video>
        <div v-if="playError" class="play-err">
          <p>{{ playError }}</p>
          <button v-if="media.ffmpeg && convertState !== 'running'" class="btn fill" @click="startConvert">Convert for browser</button>
          <span v-else-if="convertState === 'running'" class="muted">Converting video on host…</span>
        </div>
      </div>
    </div>

    <!-- Photo Lightbox -->
    <div v-if="lightbox" class="player-overlay" @click.self="lightbox = null">
      <div class="player-head">
        <b>{{ lightbox.title }}</b>
        <button class="icon-btn" @click="lightbox = null"><Icon name="material-symbols:close" /></button>
      </div>
      <div class="player-stage"><img :src="fileUrl(lightbox.path)" :alt="lightbox.title" class="lb-img" /></div>
    </div>
  </div>
</template>

<style scoped>
.media-page { display: flex; flex-direction: column; height: 100%; position: relative; }
.media-page.drag { outline: 3px dashed var(--md-primary); outline-offset: -6px; }
.sr { position: absolute; width: 1px; height: 1px; opacity: 0; pointer-events: none; }
.top { display: flex; align-items: center; justify-content: space-between; gap: 12px; padding: 18px 24px 12px; border-bottom: 1px solid var(--md-outline-variant); }
.title-row { display: flex; align-items: center; gap: 8px; }
.top h2 { margin: 0; font-size: 22px; font-weight: 500; }
.actions { display: flex; align-items: center; gap: 8px; }
.btn { display: inline-flex; align-items: center; gap: 6px; height: 38px; padding: 0 18px; border-radius: var(--r-full); font: 500 14px var(--font); cursor: pointer; border: 0; }
.btn.fill { background: var(--md-primary); color: var(--md-on-primary); }
.btn.out { background: transparent; color: var(--md-primary); border: 1px solid var(--md-outline); }
.txt { background: transparent; border: 0; color: var(--md-primary); font: 500 13px var(--font); cursor: pointer; }
.body { flex: 1; overflow: auto; padding: 20px 24px 80px; }
.empty { display: flex; flex-direction: column; align-items: center; justify-content: center; text-align: center; gap: 12px; max-width: 440px; margin: 80px auto; }
.sec { margin-bottom: 28px; }
.sec h3 { margin: 0 0 12px; font-size: 16px; font-weight: 500; }
.sec-head { display: flex; align-items: center; justify-content: space-between; margin-bottom: 12px; }
.sec-head h3 { margin: 0; }
.grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(210px, 1fr)); gap: 16px; }
.card { background: var(--md-surface-container-low); border: 1px solid var(--md-outline-variant); border-radius: 16px; overflow: hidden; cursor: pointer; transition: transform .15s ease; }
.card:hover { transform: translateY(-2px); }
.thumb { position: relative; aspect-ratio: 16 / 9; background: var(--md-surface-container-highest); display: grid; place-items: center; overflow: hidden; }
.thumb img { width: 100%; height: 100%; object-fit: cover; }
.play-badge { position: absolute; width: 44px; height: 44px; border-radius: 50%; background: rgba(0,0,0,.55); color: #fff; display: grid; place-items: center; opacity: .88; }
.ep-tag { position: absolute; top: 8px; left: 8px; background: rgba(0,0,0,.7); color: #fff; font-size: 11px; padding: 2px 7px; border-radius: 6px; }
.prog { position: absolute; left: 0; right: 0; bottom: 0; height: 4px; background: rgba(255,255,255,.25); }
.prog i { display: block; height: 100%; background: var(--md-primary); }
.meta { padding: 10px 12px; display: flex; flex-direction: column; gap: 2px; }
.meta b { font-size: 14px; font-weight: 500; }
.meta span { font-size: 12px; }
.tracks { display: flex; flex-direction: column; gap: 4px; }
.track { display: flex; align-items: center; gap: 12px; padding: 10px 14px; border-radius: 12px; cursor: pointer; }
.track:hover { background: var(--md-surface-container); }
.track.active { background: var(--md-secondary-container); color: var(--md-on-secondary-container); }
.tmeta { flex: 1; min-width: 0; display: flex; flex-direction: column; }
.photo-grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(160px, 1fr)); gap: 8px; }
.photo { aspect-ratio: 1; border-radius: 12px; overflow: hidden; cursor: pointer; background: var(--md-surface-container); }
.photo img { width: 100%; height: 100%; object-fit: cover; }
.audio-bar { position: sticky; bottom: 0; display: flex; align-items: center; justify-content: space-between; gap: 16px; padding: 10px 20px; background: var(--md-surface-container-high); border-top: 1px solid var(--md-outline-variant); }
.abar-info { display: flex; align-items: center; gap: 10px; min-width: 0; flex: 1; }
.abar-ctrl { display: flex; align-items: center; gap: 6px; }
.abar-ctrl audio { height: 34px; }
.player-overlay { position: fixed; inset: 0; z-index: 60; background: #0d0d10; color: #fff; display: flex; flex-direction: column; }
.player-head { display: flex; align-items: center; justify-content: space-between; padding: 12px 20px; background: rgba(0,0,0,.7); gap: 12px; }
.p-title { display: flex; align-items: center; gap: 10px; }
.player-stage { flex: 1; display: flex; flex-direction: column; align-items: center; justify-content: center; padding: 16px; overflow: hidden; }
.player-stage video { max-width: 100%; max-height: 100%; border-radius: 12px; background: #000; }
.play-err { margin-top: 14px; text-align: center; max-width: 480px; }
.lb-img { max-width: 100%; max-height: 100%; object-fit: contain; border-radius: 8px; }
</style>
