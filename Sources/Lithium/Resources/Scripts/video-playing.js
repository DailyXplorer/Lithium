// Only decide whether the departing tab has a candidate. The player itself ranks videos.
const videos = document.getElementsByTagNameNS('*', 'video');
for (let i = 0; ; i++) {
  const video = videos[i];
  if (!video) return false;
  if (video.paused || video.ended || !(video.readyState > 2) ||
      video.muted || !(video.volume > 0) || !(video.videoWidth > 0)) continue;
  const rect = video.getBoundingClientRect();
  if (rect.width * rect.height >= 200 * 112) return true;
}
