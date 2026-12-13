import { defineStore } from 'pinia'
import { ref, computed } from 'vue'
import { get, post, fileUrl, encodePath } from '../lib/api'
import { useUploads } from './uploads'

const VIDEO_EXT = new Set(['mp4','m4v','mkv','webm','mov','avi','wmv','flv','mpg','mpeg','ts','m2ts','ogv','3gp'])
const AUDIO_EXT = new Set(['mp3','m4a','aac','flac','wav','ogg','oga','opus','wma','aiff','aif'])
const IMAGE_EXT = new Set(['jpg','jpeg','png','gif','webp','avif','bmp'])
const SUB_EXT = new Set(['srt','vtt'])

const extOf = (p) => { const i = p.lastIndexOf('.'); return i < 0 ? '' : p.slice(i + 1).toLowerCase() }
const baseOf = (p) => p.split('/').pop() || p
const dirOf = (p) => { const i = p.lastIndexOf('/'); return i <= 0 ? '/' : p.slice(0, i) }
const stemOf = (name) => { const i = name.lastIndexOf('.'); return i < 0 ? name : name.slice(0, i) }

function cleanTitle(raw) {
  return raw
    .replace(/\b(1080p|2160p|720p|480p|4k|uhd|hdr|bluray|blu-ray|bdrip|webrip|web-dl|webdl|hdtv|x264|x265|h264|h265|hevc|aac|ac3|dts|remux|proper|repack)\b.*/i, '')
    .replace(/[._]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
}

function parseMediaItem(raw) {
  const path = raw.path
  const name = baseOf(path)
  const ext = extOf(name)
  const dir = dirOf(path)
  const stem = stemOf(name)
  const parts = path.split('/').filter(Boolean)

  if (VIDEO_EXT.has(ext)) {
    // Detect TV episode: S01E02 or 1x02
    const tvMatch = stem.match(/(?:^|[\s._-])(?:S(\d{1,2})E(\d{1,3})|(\d{1,2})x(\d{1,3}))(?:[\s._-]|$)/i)
    if (tvMatch) {
      const season = parseInt(tvMatch[1] || tvMatch[3], 10)
      const episode = parseInt(tvMatch[2] || tvMatch[4], 10)
      let show = cleanTitle(stem.slice(0, tvMatch.index))
      if (!show && parts.length >= 2) {
        const parent = parts[parts.length - 2]
        show = /^season\s*\d+$/i.test(parent) && parts.length >= 3 ? cleanTitle(parts[parts.length - 3]) : cleanTitle(parent)
      }
      const epTitle = cleanTitle(stem.slice(tvMatch.index + tvMatch[0].length)) || `Episode ${episode}`
      return { ...raw, kind: 'episode', name, ext, dir, stem, show: show || 'TV Show', season, episode, title: epTitle }
    }
    const yearMatch = stem.match(/(?:^|[\s._(-])((?:19|20)\d{2})(?:[\s._)-]|$)/)
    const year = yearMatch ? parseInt(yearMatch[1], 10) : null
    const title = cleanTitle(yearMatch ? stem.slice(0, yearMatch.index) : stem) || stem
    return { ...raw, kind: 'movie', name, ext, dir, stem, title, year }
  }
  if (AUDIO_EXT.has(ext)) {
    const album = parts.length >= 2 ? parts[parts.length - 2] : 'Music'
    const artist = parts.length >= 3 && !/^(music|media|audio)$/i.test(parts[parts.length - 3]) ? parts[parts.length - 3] : 'Unknown Artist'
    const title = stem.replace(/^\d+[\s._-]+/, '').replace(/[._]+/g, ' ').trim() || stem
    return { ...raw, kind: 'audio', name, ext, dir, stem, title, album, artist }
  }
  if (IMAGE_EXT.has(ext)) {
    const album = parts.length >= 2 ? parts[parts.length - 2] : 'Photos'
    return { ...raw, kind: 'photo', name, ext, dir, stem, title: stem, album }
  }
  if (SUB_EXT.has(ext)) {
    return { ...raw, kind: 'sub', name, ext, dir, stem }
  }
  return null
}

export const useMedia = defineStore('media', () => {
  const items = ref([])
  const subs = ref([])
  const stateMap = ref({})
  const ffmpeg = ref(false)
  const loading = ref(false)
  const query = ref('')
  const tab = ref('home') // home | movies | shows | music | photos
  const nowAudio = ref(null)

  async function load(refresh = false) {
    loading.value = true
    try {
      const [lib, st] = await Promise.all([
        get(`/api/v1/media/library${refresh ? '?refresh=1' : ''}`),
        get('/api/v1/media/state'),
      ])
      ffmpeg.value = !!lib.ffmpeg
      const parsed = []
      const subList = []
      for (const r of (lib.items || [])) {
        const it = parseMediaItem(r)
        if (!it) continue
        if (it.kind === 'sub') subList.push(it)
        else parsed.push(it)
      }
      items.value = parsed
      subs.value = subList
      const m = {}
      for (const p of (st.progress || [])) m[p.path] = p
      stateMap.value = m
    } finally {
      loading.value = false
    }
  }

  function stateOf(path) {
    return stateMap.value[path] || { pos: 0, dur: 0, watched: false, fav: false, updated: 0 }
  }

  async function saveProgress(path, patch) {
    const cur = stateOf(path)
    stateMap.value = { ...stateMap.value, [path]: { ...cur, ...patch, updated: Math.floor(Date.now() / 1000) } }
    await post('/api/v1/media/progress', { path, ...patch })
  }

  function thumbUrl(path) {
    return `/api/v1/media/thumb?path=${encodeURIComponent(path)}`
  }

  function streamUrl(path, converted = false) {
    return converted ? `/api/v1/media/stream?path=${encodeURIComponent(path)}` : fileUrl(path)
  }

  function subtitlesFor(item) {
    return subs.value.filter((s) => s.dir === item.dir && s.stem.toLowerCase().startsWith(item.stem.toLowerCase()))
  }

  async function ensureMediaFolder() {
    try {
      await fetch(`/api/v1/file${encodePath('/Media')}`, {
        method: 'PUT',
        headers: {
          'X-OD-Kind': 'dir',
          'X-OD-CSRF': document.cookie.split('; ').find((c) => c.startsWith('od_csrf='))?.slice(8) || '',
        },
        credentials: 'same-origin',
      })
    } catch { /* already exists */ }
  }

  async function uploadMedia(fileList) {
    if (!fileList || !fileList.length) return
    await ensureMediaFolder()
    const up = useUploads()
    up.enqueue(Array.from(fileList), '/Media', null)
    const off = up.onDone(() => { off(); load(true).catch(() => {}) })
  }

  const filtered = computed(() => {
    const q = query.value.trim().toLowerCase()
    if (!q) return items.value
    return items.value.filter((i) =>
      (i.title || '').toLowerCase().includes(q) ||
      (i.show || '').toLowerCase().includes(q) ||
      (i.artist || '').toLowerCase().includes(q) ||
      (i.album || '').toLowerCase().includes(q) ||
      i.name.toLowerCase().includes(q)
    )
  })

  const movies = computed(() => filtered.value.filter((i) => i.kind === 'movie').sort((a, b) => a.title.localeCompare(b.title)))
  const episodes = computed(() => filtered.value.filter((i) => i.kind === 'episode'))
  const shows = computed(() => {
    const byShow = new Map()
    for (const ep of episodes.value) {
      if (!byShow.has(ep.show)) byShow.set(ep.show, { name: ep.show, episodes: [], seasons: new Map(), poster: ep.path, mtime: ep.mtime })
      const sh = byShow.get(ep.show)
      sh.episodes.push(ep)
      if (ep.mtime > sh.mtime) sh.mtime = ep.mtime
      if (!sh.seasons.has(ep.season)) sh.seasons.set(ep.season, [])
      sh.seasons.get(ep.season).push(ep)
    }
    for (const sh of byShow.values()) {
      sh.episodes.sort((a, b) => a.season - b.season || a.episode - b.episode)
      for (const eps of sh.seasons.values()) eps.sort((a, b) => a.episode - b.episode)
    }
    return Array.from(byShow.values()).sort((a, b) => a.name.localeCompare(b.name))
  })
  const music = computed(() => filtered.value.filter((i) => i.kind === 'audio').sort((a, b) => a.album.localeCompare(b.album) || a.name.localeCompare(b.name)))
  const photos = computed(() => filtered.value.filter((i) => i.kind === 'photo').sort((a, b) => b.mtime - a.mtime))
  const videos = computed(() => filtered.value.filter((i) => i.kind === 'movie' || i.kind === 'episode'))

  const continueWatching = computed(() =>
    videos.value
      .filter((v) => { const s = stateOf(v.path); return !s.watched && s.pos > 5 })
      .sort((a, b) => stateOf(b.path).updated - stateOf(a.path).updated)
      .slice(0, 12)
  )
  const recentlyAdded = computed(() => [...videos.value].sort((a, b) => b.mtime - a.mtime).slice(0, 18))
  const favourites = computed(() => filtered.value.filter((i) => stateOf(i.path).fav))

  return {
    items, ffmpeg, loading, query, tab, nowAudio,
    movies, episodes, shows, music, photos, continueWatching, recentlyAdded, favourites,
    load, stateOf, saveProgress, thumbUrl, streamUrl, subtitlesFor, uploadMedia,
  }
})
