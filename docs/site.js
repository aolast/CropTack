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
