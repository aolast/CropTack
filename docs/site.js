const $ = selector => document.querySelector(selector);
const menu = $('#menu');
function showMenu(open) {
  $('#links').classList.toggle('open', open);
  menu.setAttribute('aria-expanded', String(open));
}
menu.onclick = () => showMenu(menu.getAttribute('aria-expanded') !== 'true');
document.addEventListener('click', event => {
  if (!menu.contains(event.target)) showMenu(false);
});
document.addEventListener('keydown', event => {
  if (event.key === 'Escape') showMenu(false);
});

const video = $('video');
const demos = document.querySelectorAll('[data-clip]');
function playDemo(button) {
  demos.forEach(item => item.setAttribute('aria-pressed', String(item === button)));
  recordingDemo.open = false;
  endPreview();
  if (video.getAttribute('src') !== button.dataset.clip) video.src = button.dataset.clip;
  video.setAttribute('aria-label', button.querySelector('span').textContent);
  $('.gallery > p').textContent = video.getAttribute('aria-label');
  video.play().catch(() => {}); // Native controls remain available if playback was blocked.
}
demos.forEach(button => button.onclick = () => playDemo(button));
new IntersectionObserver(([entry]) => {
  if (!entry.isIntersecting && video.currentTime > 0) video.pause();
}).observe(video);

// Only the sample video is affected. Never request screen or microphone access.
const recordingDemo = $('#recordDemo');
const controls = recordingDemo.querySelectorAll('button');
for (const button of controls) {
  button.onclick = () => {
    const enabled = button.getAttribute('aria-pressed') !== 'true';
    button.setAttribute('aria-pressed', String(enabled));
    if (button.id === 'demoCover') video.classList.toggle('covered', enabled);
  };
}
recordingDemo.onkeydown = event => {
  if (event.key === 'Escape') {
    recordingDemo.open = false;
    recordingDemo.querySelector('summary').focus();
  }
};
recordingDemo.ontoggle = () => {
  if (recordingDemo.open) return;
  controls.forEach(button => button.setAttribute('aria-pressed', 'false'));
  video.classList.remove('covered');
};

// Preview a range of the current demo without changing the original video.
const trim = $('#trim'), interval = $('#interval');
let start, end, previewFrame;
function endPreview() {
  if (previewFrame !== undefined) {
    cancelAnimationFrame(previewFrame);
    previewFrame = undefined;
    video.pause();
    video.loop = true;
  }
}
function showRange() {
  interval.value = interval.dataset.range.replace('%1$@',start.toFixed(1)).replace('%2$@',end.toFixed(1));
}
function resetRange() {
  endPreview();
  if (!Number.isFinite(video.duration) || video.duration <= 0) return;
  start = 0;
  end = video.duration;
  showRange();
  trim.hidden = false;
}
video.addEventListener('emptied', () => { trim.hidden = true; });
video.addEventListener('loadedmetadata', resetRange);
video.addEventListener('pause', () => { if (video.paused) endPreview(); });
if (video.readyState >= 1) resetRange();
$('#resetRange').onclick = resetRange;
function setBoundary(first) {
  video.pause();
  endPreview();
  const time = video.currentTime;
  if (first) {
    start = Math.min(time, video.duration - 0.1);
    if (start >= end) end = video.duration;
  } else {
    end = Math.max(time, 0.1);
    if (end <= start) start = 0;
  }
  showRange();
}
$('#markIn').onclick = () => setBoundary(true);
$('#markOut').onclick = () => setBoundary(false);
$('.player').addEventListener('keydown', event => {
  if (!trim.open || trim.hidden || event.metaKey || event.ctrlKey || event.altKey) return;
  if (event.code === 'KeyI' || event.code === 'KeyO') {
    event.preventDefault();
    setBoundary(event.code === 'KeyI');
  }
  if (event.key === 'Escape') trim.open = false;
});
trim.ontoggle = () => { if (!trim.open) endPreview(); };
$('#playRange').onclick = () => {
  endPreview();
  video.loop = false;
  video.currentTime = start;
  function checkTime() {
    if (video.currentTime >= end) endPreview();
    else previewFrame = requestAnimationFrame(checkTime);
  }
  previewFrame = requestAnimationFrame(checkTime);
  video.play().catch(() => { if (video.paused) endPreview(); });
};

// Release filenames include the version. Keep the static DMG usable while
// GitHub responds, and if the public API is offline or rate-limited.
async function updateDownload() {
  const response = await fetch('https://api.github.com/repos/aolast/CropTack/releases/latest', {
    referrerPolicy: 'no-referrer'
  });
  if (!response.ok) return;
  const release = await response.json();
  const match = /^v(\d+\.\d+\.\d+)$/.exec(release.tag_name);
  if (!match || release.draft || release.prerelease) return;
  // An older cached API response must never downgrade the bundled link.
  const bundled = /\/v([0-9.]+)\//.exec($('#download').href)[1].split('.').map(Number);
  const delta = match[1].split('.').map((part,i) => Number(part)-bundled[i]);
  if (!(delta.find(n => n !== 0) > 0)) return;
  const name = `CropTack-${match[1]}-arm64.dmg`;
  if (release.assets.some(asset => asset.name === name && asset.state === 'uploaded' && asset.size > 0)) {
    $('#download').href = `https://github.com/aolast/CropTack/releases/download/${match[0]}/${name}`;
  }
}
updateDownload().catch(() => {}); // Leave the direct fallback link in place.
