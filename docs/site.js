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
$('#watch').onclick = () => playDemo(demos[0]);
new IntersectionObserver(([entry]) => {
  if (!entry.isIntersecting && video.currentTime > 0) video.pause();
}).observe(video);

// The sample editor only operates on the bundled wallpaper.
const scene = $('.scene');
const photo = $('#alpine');
const box = $('#selection');
const toolbar = $('#toolbar');
const floating = $('#floating');
const canvas = $('canvas');
const ctx = canvas.getContext('2d');
const statusMessage = $('[role=status]');
const arrows = [];
const clamp = (x, min, max) => Math.max(min, Math.min(max, x));
let timer, drawing = false;

function notify(key) {
  statusMessage.textContent = statusMessage.dataset[key];
  clearTimeout(timer);
  timer = setTimeout(() => statusMessage.textContent = '', 2200);
}
function setTool(mark) {
  drawing = mark;
  $('#move').setAttribute('aria-pressed', String(!drawing));
  $('#mark').setAttribute('aria-pressed', String(drawing));
  box.classList.toggle('drawing', drawing);
}
$('#move').onclick = () => setTool(false);
$('#mark').onclick = () => { setTool(true); notify('drawing'); };

function positionToolbar() {
  const x = box.offsetLeft + (box.offsetWidth - toolbar.offsetWidth) / 2;
  const y = box.offsetTop + box.offsetHeight + (scene.clientHeight < 320 ? 10 : 15);
  toolbar.style.left = clamp(x, 6, scene.clientWidth - toolbar.offsetWidth - 6) + 'px';
  toolbar.style.top = (y + toolbar.offsetHeight + 6 <= scene.clientHeight
    ? y : Math.max(5, box.offsetTop - toolbar.offsetHeight - 12)) + 'px';
  $('#size').style.bottom = box.offsetTop < 38 || toolbar.offsetTop < box.offsetTop
    ? 'calc(100% - 34px)' : '';
}
function move(target, x, y) {
  target.style.left = clamp(x, 10, scene.clientWidth - target.offsetWidth - 12) + 'px';
  target.style.top = clamp(y, 11, scene.clientHeight - target.offsetHeight - 10) + 'px';
  if (target === box) positionToolbar();
}

function render() {
  ctx.clearRect(0, 0, canvas.width, canvas.height);
  ctx.fillStyle = '#ff4623';
  for (const [x, y, endX, endY] of arrows) {
    const length = Math.hypot(endX - x, endY - y);
    const head = Math.min(38, length * .4);
    ctx.save();
    ctx.translate(x, y);
    ctx.rotate(Math.atan2(endY - y, endX - x));
    ctx.beginPath();
    ctx.moveTo(0, -3);
    ctx.lineTo(length - head, -5);
    ctx.lineTo(length - head, -head / 2);
    ctx.lineTo(length, 0);
    ctx.lineTo(length - head, head / 2);
    ctx.lineTo(length - head, 5);
    ctx.lineTo(0, 3);
    ctx.fill();
    ctx.restore();
  }
  $('#undo').disabled = !arrows.length;
}
$('#undo').onclick = () => { arrows.pop(); render(); };

// Match the CSS object-fit: cover crop, including the mobile focal point.
function sourceRect() {
  const {width, height, left, top} = scene.getBoundingClientRect();
  const frame = box.getBoundingClientRect();
  const scale = Math.min(photo.naturalWidth / width, photo.naturalHeight / height);
  const focalX = parseFloat(getComputedStyle(photo).objectPosition) / 100;
  const x = (frame.left - left) * scale + (photo.naturalWidth - width * scale) * focalX;
  const y = (frame.top - top) * scale + (photo.naturalHeight - height * scale) / 2;
  return [x, y, frame.width * scale, frame.height * scale].map(Math.round);
}
function reset() {
  box.removeAttribute('style');
  $('.cursor').style.display = '';
  box.hidden = toolbar.hidden = false;
  floating.hidden = true;
  statusMessage.textContent = '';
  arrows.length = 0;
  setTool(false);
  if (!photo.naturalWidth) return;
  const [, , width, height] = sourceRect();
  canvas.width = width;
  canvas.height = height;
  $('#size').textContent = width + ' × ' + height;
  render();
  positionToolbar();
}
photo.onload = reset;
new ResizeObserver(reset).observe(scene);
$('#reset').onclick = reset;

function draggable(target) {
  target.onpointerdown = event => {
    if (event.button !== 0 || event.target.closest('button')) return;
    $('.cursor').style.display = 'none';
    const {clientX, clientY, pointerId} = event;
    const {offsetLeft, offsetTop} = target;
    const rect = target.getBoundingClientRect();
    const point = e => [(e.clientX - rect.left) * canvas.width / rect.width,
                        (e.clientY - rect.top) * canvas.height / rect.height];
    const annotate = drawing && target === box;
    if (annotate) arrows.push([...point(event), ...point(event)]);
    target.setPointerCapture(pointerId);
    target.onpointermove = e => {
      if (e.pointerId !== pointerId) return;
      if (annotate) {
        arrows.at(-1)?.splice(2, 2, ...point(e));
        render();
      } else {
        move(target, offsetLeft + e.clientX - clientX, offsetTop + e.clientY - clientY);
      }
    };
    target.onlostpointercapture = () => { target.onpointermove = null; };
  };
  target.onkeydown = event => {
    const delta = {ArrowRight:[1,0], ArrowLeft:[-1,0], ArrowDown:[0,1], ArrowUp:[0,-1]}[event.key];
    if (!delta) return;
    event.preventDefault();
    $('.cursor').style.display = 'none';
    move(target, target.offsetLeft + delta[0] * 8, target.offsetTop + delta[1] * 8);
  };
}
draggable(box);
draggable(floating);

function snapshot() {
  const image = document.createElement('canvas');
  image.width = canvas.width;
  image.height = canvas.height;
  const output = image.getContext('2d');
  output.drawImage(photo, ...sourceRect(), 0, 0, image.width, image.height);
  output.drawImage(canvas, 0, 0);
  return image;
}
$('#save').onclick = () => {
  const link = document.createElement('a');
  link.href = snapshot().toDataURL();
  link.download = 'CropTack.png';
  link.click();
};
$('#copy').onclick = async () => {
  try {
    const image = snapshot();
    const png = new Promise(resolve => image.toBlob(resolve));
    await navigator.clipboard.write([new ClipboardItem({'image/png': png})]);
    notify('copied');
  } catch { notify('error'); }
};
$('#pin').onclick = () => {
  $('#floating img').src = snapshot().toDataURL();
  floating.style.width = box.offsetWidth + 'px';
  floating.style.height = box.offsetHeight + 'px';
  floating.hidden = false;
  move(floating, box.offsetLeft, box.offsetTop);
  box.hidden = toolbar.hidden = true;
  $('#floating button').focus({preventScroll:true});
  notify('pinned');
};
function closePin() {
  floating.hidden = true;
  box.hidden = toolbar.hidden = false;
  statusMessage.textContent = '';
  $('#pin').focus({preventScroll:true});
}
$('#floating button').onclick = closePin;
scene.addEventListener('keydown', event => {
  if (event.key === 'Escape' && !floating.hidden) closePin();
});
