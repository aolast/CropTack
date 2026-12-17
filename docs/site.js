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
  if (video.getAttribute('src') !== button.dataset.clip) video.src = button.dataset.clip;
  video.setAttribute('aria-label', button.querySelector('span').textContent);
  $('.gallery > p').textContent = video.getAttribute('aria-label');
  video.play().catch(() => {}); // Native controls remain available if playback was blocked.
}
demos.forEach(button => button.onclick = () => playDemo(button));
new IntersectionObserver(([entry]) => {
  if (!entry.isIntersecting && video.currentTime > 0) video.pause();
}).observe(video);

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
