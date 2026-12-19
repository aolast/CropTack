import { $, density, clamp, drawDesktop, drawNote, place } from './workspace.js';
import { invalidatePatterns, markup, region, setupTools, selectTool, resetMarks, beginMark, redraw, beginEdit, cancelEdit } from './markup.js?v=7';

const stage = $('.stage');
const box = $('#selection');
const toolbar = $('#toolbar');
const words = $('#words');
const column = $('#column');
let columnText = '', cancelColumn;
const glyphs = [];
const note = $('#note');
const ink = $('#ink');
const photo = $('#snapshot');
const hint = $('.guidance [role=status]');

const review = $('#review');
const draft = $('#draft');
const menu = $('#context');
const guides = $('#guides');
const tip = $('#tip');
const hud = $('#hud');
const form = $('#dimensions');
let layout, frame, source, pinned = false, editing = false;
let copied = '', hintTimer, hudTimer, showGuides = true, zoom = 1;
let lines = [];
const format = (pattern,a,b) => pattern.replace('%1$@',a).replace('%2$@',b);
function setHint(key) {
  clearTimeout(hintTimer);
  if (layout?.small && key==='ready') key = 'mobile';
  if (layout?.small && key==='pinned') key = 'touch';
  hint.textContent = hint.dataset[key];
}
function notify(key) {
  setHint(key);
  hintTimer = setTimeout(() => setHint(box.hidden?'start':pinned?'pinned':'ready'),3200);
}
function feedback(text) {
  clearTimeout(hudTimer);
  hud.hidden = false;
  hud.textContent = text;
  hudTimer = setTimeout(()=>hud.hidden=true,1100);
}
function showToolbar() {
  toolbar.hidden = box.hidden || (pinned && !editing);
  if (toolbar.hidden) return;
  const {x,y,w,h} = frame;
  const {W,H} = layout;
  const strip = $('.strip');
  const pitch = W < 330 ? 27 : 34;
  toolbar.style.setProperty('--pitch',pitch+'px');
  const slots = clamp(Math.floor((W-18)/pitch)-8,1,editing?11:9);
  strip.style.width = (slots*pitch-4)+'px';
  if (strip.dataset.reset) {
    strip.scrollLeft = 0;
    delete strip.dataset.reset;
  }
  strip.onscroll();
  const tw = toolbar.offsetWidth, th = toolbar.offsetHeight;
  const below = y+h*zoom+th+14 < H || (y<th+14 && y < H-y-h*zoom);
  toolbar.style.left = clamp(editing && w*zoom<tw?x+(w*zoom-tw)/2:x+w*zoom-tw,5,W-tw-5)+'px';
  toolbar.style.top = clamp(below ? y+h*zoom+9 : y-th-9,5,H-th-5)+'px';
  toolbar.classList.toggle('above',!below);
  positionSize(below);
  tip.textContent = layout.small && !markup.tool ? hint.dataset.mobile : markup.tool ? tip.dataset.draw : tip.dataset.adjust;
  tip.style.bottom = toolbar.offsetTop+th>H-56 ? 'auto' : '';
  tip.style.top = tip.style.bottom==='auto'?'12px':'';
}
function positionSize(below=true) {
  const size = $('#size');
  size.style.left = Math.min(0,layout.W-frame.x-size.offsetWidth-4)+'px';
  size.style.top = (below && frame.y>36 ? -32 : !below && frame.y+frame.h+34<layout.H?frame.h+8:5)+'px';
}
setupTools(showToolbar);

// Expose only the glyphs whose centers fall within the captured rectangle.
// Keep the native selection and copy behavior aligned with the screenshot.
function textLayer(lines) {
  const {x,y,w,h} = source;
  clearColumn();
  glyphs.length = 0;
  words.replaceChildren();
  for (const line of lines) {
    if (line.y < y || line.y >= y+h) continue;
    let first = -1, last = -1;
    for (let i=0; i<line.value.length; i++) {
      const center = line.x + (line.edges[i]+line.edges[i+1])/2;
      if (center < x || center >= x+w) continue;
      if (first < 0) first = i;
      last = i;
    }
    if (first < 0) continue;
    const hidden = markup.marks.some(mark => {
      if (!['redact','mosaic','blur'].includes(mark.tool)) return false;
      const r = region(mark);
      return r.x < line.x+line.edges[last+1]-x && r.x+r.w > line.x+line.edges[first]-x &&
        r.y < line.y+line.size/2-y && r.y+r.h > line.y-line.size/2-y;
    });
    if (hidden) continue;
    glyphs.push({line,first,last});
    const span = document.createElement('span');
    span.textContent = line.value.slice(first,last+1);
    const height = line.size+6;
    Object.assign(span.style, {font:line.font, lineHeight:height+'px',
      left:line.x+line.edges[first]-x+'px', top:line.y-y-height/2+'px'});
    words.append(span,document.createTextNode('\n'));
  }
}


function capture(rect,final=true) {
  source = {...rect};
  frame = {...rect};
  const {x,y,w,h} = frame;
  place(box,frame);
  box.hidden = false;
  if (photo.width !== w*density || photo.height !== h*density) {
    photo.width = w*density;
    photo.height = h*density;
  }
  invalidatePatterns();
  const ctx = photo.getContext('2d');
  ctx.setTransform(density,0,0,density,0,0);
  ctx.translate(-x,-y);
  ctx.drawImage($('#screen'),0,0,layout.W,layout.H);
  const n = layout.note;
  const notes = x+w>n.x && y+h>n.y && x<n.x+n.w && y<n.y+n.h ? drawNote(ctx,n) : [];
  if (ink.width !== photo.width || ink.height !== photo.height) {
    ink.width = photo.width;
    ink.height = photo.height;
  }
  $('#size').textContent = format($('#size').dataset.size,photo.width,photo.height);
  positionSize();
  redraw();
  stage.classList.remove('capturing');
  if (final) {
    lines = [...layout.text,...notes];
    stage.classList.remove('idle');
    stage.classList.add('pending');
    showToolbar();
    setHint('ready');
  }
}


function clearFrame() {
  cancelColumn?.();
  clearColumn();
  review.close();
  stage.onpointermove = stage.onlostpointercapture = null;
  box.hidden = toolbar.hidden = menu.hidden = form.hidden = guides.hidden = hud.hidden = true;
  pinned = editing = false;
  zoom = 1;
  box.style.opacity = box.style.transform = '';
  words.replaceChildren();
  stage.className = 'stage idle';
  $('.strip').dataset.reset = 'true';
  resetMarks();
}
function start() {
  clearFrame();
  stage.className = 'stage capturing';
  tip.textContent = tip.dataset.drag;
  tip.style.top = tip.style.bottom = '';
  stage.focus({preventScroll:true});
  setHint('start');
}
function reset() {
  clearFrame();
  capture(layout.initial);
}
function pin() {
  if (box.hidden) return;
  stage.className = 'stage pinned';
  pinned = true;
  editing = false;
  menu.hidden = toolbar.hidden = form.hidden = guides.hidden = true;
  selectTool(null);
  textLayer(lines);
  box.focus({preventScroll:true});
  setHint('pinned');
}
function edit() {
  if (!pinned || editing) return;
  clearColumn();
  editing = true;
  stage.classList.add('editing');
  $('.strip').dataset.reset = 'true';
  getSelection().removeAllRanges();
  beginEdit();
  showToolbar();
  setHint('drawing');
}
function close() {
  if (editing) { cancelEdit(); pin(); return; }
  clearFrame();
  stage.focus({preventScroll:true});
  setHint('start');
}
function scan() {
  // The bundled example contains no machine-readable codes.
  feedback(hud.dataset.none);
}
$('#pin').onclick = $('#done').onclick = pin;
$('#cancel').onclick = close;
$('#new').onclick = $('#snap').onclick = start;
$('#again').onclick = () => {
  start();
  $('#desktop').scrollIntoView({block:'center'});
};
$('#browser').onclick = $('#reset').onclick = () => { reset(); stage.focus({preventScroll:true}); };
$('#try').onclick = event => {
  event.preventDefault();
  reset();
  $('#desktop').scrollIntoView({block:'center'});
  stage.focus({preventScroll:true});
};
stage.ondblclick = event => {
  if (!pinned || editing || event.target.closest('button,textarea')) return;
  const p = local(point(event));
  if (p.x>=0 && p.y>=0 && p.x<=frame.w && p.y<=frame.h) close();
};

function showSize() {
  if (pinned || markup.marks.length) return;
  form.hidden = false;
  for (const [i,v] of [frame?.w||200,frame?.h||100].entries()) {
    form.elements[i].max = (i?layout.H:layout.W)*density;
    form.elements[i].value = v*density;
  }
  form.style.left = clamp(frame?.x||12,5,layout.W-form.offsetWidth-5)+'px';
  form.style.top = Math.max(5,(frame?.y||52)-46)+'px';
  form.elements[0].select();
}
$('#size').onclick = showSize;
form.onsubmit = event => {
  event.preventDefault();
  const w = form.elements[0].valueAsNumber/density, h = form.elements[1].valueAsNumber/density;
  form.hidden = true;
  capture({x:clamp(frame?.x||0,0,layout.W-w),y:clamp(frame?.y||0,0,layout.H-h),w,h});
  stage.focus({preventScroll:true});
};

function point(event) {
  const bounds = stage.getBoundingClientRect();
  return {x:clamp(Math.round(event.clientX-bounds.left),0,layout.W),
          y:clamp(Math.round(event.clientY-bounds.top),0,layout.H)};
}
function area(a,b) {
  return {x:Math.min(a.x,b.x),y:Math.min(a.y,b.y),w:Math.abs(a.x-b.x),h:Math.abs(a.y-b.y)};
}

function guide(p) {
  if (!showGuides) return;
  guides.hidden = false;
  guides.style.left = p.x+'px';
  guides.style.top = p.y+'px';
  const glass = $('#guides div');
  glass.style.left = p.x+168<layout.W ? '20px' : Math.max(4-p.x,-164)+'px';
  glass.style.top = p.y+190<layout.H ? '20px' : Math.max(4-p.y,-188)+'px';
  const ctx = $('#guides canvas').getContext('2d');
  ctx.imageSmoothingEnabled = false;
  const x = clamp(p.x*density,0,layout.W*density-1);
  const y = clamp(p.y*density,0,layout.H*density-1);
  const sx = clamp(x-8,0,layout.W*density-17), sy=clamp(y-8,0,layout.H*density-17);
  ctx.drawImage($('#screen'),sx,sy,17,17,0,0,136,136);
  ctx.fillStyle = '#80808070';
  for (let i=1;i<17;i++) {
    ctx.fillRect(i*8,0,1,136);
    ctx.fillRect(0,i*8,136,1);
  }
  const cx = (x-sx)*8+4, cy = (y-sy)*8+4;
  ctx.beginPath();
  ctx.rect(cx-4,cy-4,8,8);
  ctx.moveTo(0,cy); ctx.lineTo(cx-4,cy);
  ctx.moveTo(cx+4,cy); ctx.lineTo(136,cy);
  ctx.moveTo(cx,0); ctx.lineTo(cx,cy-4);
  ctx.moveTo(cx,cy+4); ctx.lineTo(cx,136);
  for (const [color,width] of [['#fff',2.5],['#087fffe6',1.5]]) {
    ctx.strokeStyle = color;
    ctx.lineWidth = width;
    ctx.stroke();
  }
  const label = $('#guides span');
  label.textContent = format(label.dataset.label,x,y);
}

function zoomTo(factor,anchor) {
  if (!pinned) return;
  const max = Math.min(layout.W/frame.w,layout.H/frame.h,5);
  const next = clamp(factor,.3,max);
  const ox = anchor?.x ?? frame.x+frame.w*zoom/2;
  const oy = anchor?.y ?? frame.y+frame.h*zoom/2;
  frame.x = clamp(ox-(ox-frame.x)*next/zoom,0,layout.W-frame.w*next);
  frame.y = clamp(oy-(oy-frame.y)*next/zoom,0,layout.H-frame.h*next);
  zoom = next;
  place(box,frame);
  box.style.transformOrigin = '0 0';
  box.style.transform = 'scale('+zoom+')';
  feedback(hud.dataset.zoom.replace('%@',Math.round(zoom*100)+'%'));
  if (editing) showToolbar();
}
$('#larger').onclick = () => zoomTo(zoom*1.25);
$('#smaller').onclick = () => zoomTo(zoom*.8);
$('#fit').onclick = () => zoomTo(1);
box.addEventListener('wheel',event=>{
  if (event.defaultPrevented || !pinned) return;
  event.preventDefault();
  const factor = event.deltaY<0?1:-1;
  if (event.ctrlKey) {
    const opacity = clamp(Number(box.style.opacity||1)+factor*.05,.1,1);
    box.style.opacity = opacity;
    feedback(hud.dataset.opacity.replace('%@',Math.round(opacity*100)+'%'));
  } else zoomTo(zoom*1.1**factor,point(event));
},{passive:false});

function local(p) { return {x:(p.x-frame.x)/zoom,y:(p.y-frame.y)/zoom}; }
async function pick(point) {
  const rgb = flattened().getContext('2d').getImageData(point.x*density,point.y*density,1,1).data;
  const hex = '#'+Array.from(rgb.slice(0,3),v=>v.toString(16).padStart(2,'0')).join('').toUpperCase();
  try { await navigator.clipboard.writeText(hex); } catch {}
  feedback(hex);
}
function applyCrop() {
  const mark = markup.marks.at(-1);
  if (mark?.tool!=='crop') return;
  const r = region(mark);
  markup.marks.pop();
  const x = Math.max(0,r.x), y = Math.max(0,r.y);
  const w = Math.min(frame.w-x,r.w),h = Math.min(frame.h-y,r.h);
  if (w<3 || h<3) { redraw(); return; }
  for (const m of markup.marks) {
    for (const p of new Set(m.points)) { p.x-=x; p.y-=y; }
  }
  selectTool(null);
  const prev = {x:frame.x+x*zoom,y:frame.y+y*zoom};
  capture({x:source.x+x,y:source.y+y,w,h});
  if (pinned) { Object.assign(frame,prev); place(box,frame); }
}

stage.addEventListener('pointerdown',event => {
  if (!event.isPrimary || event.button!==0 || event.target.closest('button,textarea,input,form,#toolbar,.dock,#context')) return;
  if (pinned && !editing && box.contains(event.target)) {
    if (event.metaKey || event.ctrlKey) return selectColumn(event);
    clearColumn();
  }
  if (!event.altKey && event.target.closest('#words span')) return;
  const inside = box.contains(event.target);
  if (pinned && !inside) return;
  event.preventDefault();
  window.getSelection().removeAllRanges();
  stage.focus({preventScroll:true});
  const id = event.pointerId;
  const origin = point(event);
  const prev = {...frame};
  const corner = event.target.dataset.corner;
  const anchor = corner ? {
    x:prev.x+(corner.includes('w')?prev.w:0),
    y:prev.y+(corner.includes('n')?prev.h:0)
  } : origin;
  const mark = inside && markup.tool && !corner;
  if (mark && markup.tool==='picker') return pick(local(origin));
  const draw = mark ? beginMark(local(origin),event) : null;
  if (mark && !draw) return;
  if (!mark && inside && !pinned && markup.marks.length) return;
  let moved = false;
  stage.setPointerCapture(id);
  stage.onpointermove = e => {
    if (e.pointerId!==id) return;
    const p = point(e);
    const dx=p.x-origin.x, dy=p.y-origin.y;
    if (!moved && Math.hypot(dx,dy)<3) return;
    if (!moved) {
      if (!inside) {
        box.hidden = toolbar.hidden = true;
        resetMarks();
        tip.textContent = tip.dataset.drag;
      }
      stage.classList.add('dragging');
      moved = true;
    }
    if (draw) return draw(local(p),e);
    if (!pinned) guide(p);
    if (inside && !corner) {
      const x = clamp(prev.x+dx,0,layout.W-prev.w*zoom);
      const y = clamp(prev.y+dy,0,layout.H-prev.h*zoom);
      if (pinned) {
        frame = {...prev,x,y};
        place(box,frame);
      } else capture({...prev,x,y},false);
    } else {
      const r = area(anchor,p);
      if (corner==='n'||corner==='s') { r.x=prev.x; r.w=prev.w; }
      if (corner==='e'||corner==='w') { r.y=prev.y; r.h=prev.h; }
      if (r.w>=3 && r.h>=3) capture(r,false);
    }
  };
  stage.onlostpointercapture = e => {
    if (e.pointerId!==id) return;
    stage.onpointermove = stage.onlostpointercapture = null;
    stage.classList.remove('dragging');
    guides.hidden = true;
    if (!moved) return;
    if (box.hidden) return start();
    if (markup.tool==='crop') applyCrop();
    if (!pinned && !mark) capture(frame);
    else showToolbar();
  };
});
function clearColumn() {
  columnText = '';
  column.replaceChildren();
}

// Use the original image coordinates so the same glyphs are selected at any zoom.
function selectColumn(event) {
  event.preventDefault();
  const id = event.pointerId;
  const origin = local(point(event));
  const selection = getSelection();
  const previous = selection.rangeCount ? selection.getRangeAt(0).cloneRange() : null;
  const oldText = columnText, oldMarks = [...column.children];
  selection.removeAllRanges();
  clearColumn();
  box.focus({preventScroll:true});
  stage.setPointerCapture(id);
  const outline = document.createElement('b');
  outline.className = 'marquee';
  stage.onpointermove = e => {
    if (e.pointerId!==id) return;
    const r = area(origin,local(point(e)));
    const rows = new Map();
    clearColumn();
    for (const {line,first,last} of glyphs) {
      const y = line.y-source.y;
      if (y<r.y || y>r.y+r.h) continue;
      const x = line.x-source.x, edges = line.edges;
      let start = -1, end;
      for (let i=first; i<=last; i++) {
        const center = x+(edges[i]+edges[i+1])/2;
        if (center<r.x || center>r.x+r.w) continue;
        if (start<0) start = i;
        end = i+1;
      }
      if (start<0) continue;
      const mark = document.createElement('b');
      place(mark,{x:x+edges[start],y:y-line.size/2,w:edges[end]-edges[start],h:line.size});
      column.append(mark);
      const text = line.value.slice(start,end);
      rows.set(y,rows.has(y) ? rows.get(y)+' '+text : text);
    }
    columnText = [...rows.values()].join('\n');
    place(outline,r);
    column.append(outline);
  };
  function finish(cancel) {
    stage.onpointermove = stage.onlostpointercapture = stage.onpointercancel = cancelColumn = null;
    outline.remove();
    if (stage.hasPointerCapture(id)) stage.releasePointerCapture(id);
    if (cancel) {
      columnText = oldText;
      column.replaceChildren(...oldMarks);
      if (previous) selection.addRange(previous);
    }
  }
  stage.onlostpointercapture = () => finish(false);
  stage.onpointercancel = cancelColumn = () => finish(true);
}
function selectedText() {
  if (columnText) return columnText;
  const sel = getSelection();
  if (!sel.isCollapsed && words.contains(sel.anchorNode) && words.contains(sel.focusNode))
    return sel.toString().trim();
  return '';
}
// On touch screens, a tap selects the line. A drag selects part of it.
words.onpointerdown = event => {
  const span = event.target.closest('span');
  if (event.altKey || event.metaKey || event.ctrlKey || !span || event.pointerType === 'mouse') return;
  event.preventDefault();
  span.setPointerCapture(event.pointerId);
  const sel = getSelection();
  sel.selectAllChildren(span);
  const text = span.firstChild;
  const range = document.createRange();
  const edges = [span.getBoundingClientRect().left];
  for (let i=1; i<=text.length; i++) {
    range.setStart(text,0);
    range.setEnd(text,i);
    edges.push(range.getBoundingClientRect().right);
  }
  const index = x => edges.reduce((best,v,i)=>Math.abs(x-v)<Math.abs(x-edges[best]) ? i : best,0);
  const first = index(event.clientX);
  span.onpointermove = e => {
    if (Math.abs(e.clientX-event.clientX)>5) sel.setBaseAndExtent(text,first,text,index(e.clientX));
  };
  span.onlostpointercapture = () => { span.onpointermove = null; if (selectedText()) openMenu(point(event),true); };
};

function allText() {
  return Array.from(words.children,span=>span.textContent).join('\n').trim();
}
function reviewText() {
  const chosen = selectedText();
  draft.value = chosen || allText();
  if (!draft.value) return notify('empty');
  const labels = $('[data-act=review] b').dataset;
  $('#reviewLabel').textContent = chosen ? labels.selection : labels.all;
  $('#review p').hidden = true;
  menu.hidden = true;
  review.showModal();
  draft.select();
}
$('#dismiss').onclick = () => review.close();
$('#joinLines').onclick = () => {
  draft.value = draft.value.trim().replace(/\s*\n\s*/g,' ');
  draft.focus();
};
$('#copyDraft').onclick = async () => {
  const text = draft.value;
  if (!text) return draft.focus();
  try {
    await navigator.clipboard.writeText(text);
    remember(text);
    review.close();
  } catch {
    $('#review p').hidden = false;
    draft.select();
  }
};
draft.onkeydown = event => {
  if (event.key==='Enter' && !event.shiftKey && !event.isComposing) {
    event.preventDefault();
    $('#copyDraft').click();
  }
};
function remember(value) {
  copied = value;
  $('#insert').hidden = false;
  notify('done');
}
async function copyText(value) {
  if (!value) return notify('empty');
  try {
    await navigator.clipboard.writeText(value);
    remember(value);
  } catch {
    if (!selectedText()) getSelection().selectAllChildren(words);
    notify('failed');
  }
}
document.addEventListener('copy',event => {
  if (review.open) return;
  const value = selectedText();
  if (!value || document.activeElement === note || !event.clipboardData) return;
  event.clipboardData.setData('text/plain',value);
  event.preventDefault();
  remember(value);
});
function focusNote() {
  const n = layout.note;
  if (!box.hidden && frame.x+frame.w > n.x && frame.y+frame.h > n.y && frame.x < n.x+n.w && frame.y < n.y+n.h) clearFrame();
  stage.classList.remove('capturing');
  note.focus({preventScroll:true});
  setHint('paste');
}
$('#notes').onclick = focusNote;
$('#insert').onclick = () => {
  focusNote();
  note.setRangeText(copied,note.selectionStart,note.selectionEnd,'end');
  note.scrollTop = note.scrollHeight;
  notify('inserted');
};
note.addEventListener('paste',() => notify('inserted'));

function flattened() {
  const canvas = document.createElement('canvas');
  canvas.width = photo.width;
  canvas.height = photo.height;
  const ctx = canvas.getContext('2d');
  ctx.drawImage(photo,0,0);
  ctx.drawImage(ink,0,0);
  return canvas;
}
$('#save').onclick = () => {
  const link = document.createElement('a');
  link.href = flattened().toDataURL();
  link.download = 'CropTack.png';
  link.click();
  if (!pinned) close();
};
$('#copy').onclick = async () => {
  try {
    const png = new Promise(resolve => flattened().toBlob(resolve));
    await navigator.clipboard.write([new ClipboardItem({'image/png':png})]);
    if (!pinned) close();
    notify('copied');
  } catch { notify('error'); }
};

function openMenu(p,touch=false) {
  const chosen = selectedText();
  menu.querySelector('[data-act=copySelection]').hidden = !chosen;
  menu.querySelector('[data-act=copyAll]').disabled = !allText();
  const action = menu.querySelector('[data-act=review]');
  action.disabled = !allText();
  const label = action.querySelector('b');
  label.textContent = chosen ? label.dataset.selection : label.dataset.all;
  menu.classList.toggle('touch',touch);
  menu.hidden = false;
  const left = clamp(p.x-10,4,layout.W-menu.offsetWidth-4);
  const top = touch ? p.y-menu.offsetHeight-20 : p.y;
  menu.style.left = left+'px';
  menu.style.top = clamp(top,5,layout.H-menu.offsetHeight-5)+'px';
}
stage.oncontextmenu = event => {
  if (event.target===note || event.target.id==='entry') return;
  event.preventDefault();
  if (pinned && !editing && box.contains(event.target)) openMenu(point(event));
  else if (!pinned) close();
};
menu.onpointerdown = event => event.preventDefault();
menu.onmousedown = event => event.preventDefault();
menu.onclick = event => {
  const button = event.target.closest('[data-act]');
  if (!button) return;
  menu.hidden = true;
  const actions = {
    copyImage:()=>$('#copy').click(),
    copySelection:()=>copyText(selectedText()),
    copyAll:()=>copyText(allText()), review:reviewText,
    edit, save:()=>$('#save').click(), scanCodes:scan, closePin:close
  };
  actions[button.dataset.act]();
};
document.addEventListener('pointerdown',event=>{
  if (!menu.contains(event.target)) menu.hidden = true;
  if (!form.contains(event.target)) form.hidden = true;
});
function expand() {
  const expanded = $('#desktop').classList.toggle('expanded');
  const button = $('#expand');
  button.title = expanded ? button.dataset.close : button.dataset.open;
  button.setAttribute('aria-label',button.title);
  if (!expanded) $('#desktop').scrollIntoView({block:'center'});
}
$('#expand').onclick = expand;

$('#desktop').addEventListener('keydown',e => {
  if (review.open || ($('#colors').hasAttribute('popover') && $('#colors').matches(':popover-open'))) return;
  if (e.key==='Escape') {
    if (cancelColumn) return cancelColumn();
    if (!form.hidden) form.hidden = true;
    else if (!menu.hidden) menu.hidden = true;
    else if (editing) close();
    else if (markup.tool) { selectTool(null); showToolbar(); }
    else if (!box.hidden || stage.classList.contains('capturing')) close();
    else if ($('#desktop').classList.contains('expanded')) expand();
    return;
  }
  if (e.target.closest('#palette input') || e.target===note || !form.hidden) return;
  if (!e.ctrlKey && !e.metaKey && !e.shiftKey && e.altKey && e.code==='KeyA') {
    e.preventDefault();
    start();
    return;
  }
  const cmd = e.ctrlKey || e.metaKey;
  if (!cmd && !pinned && e.code==='KeyF') { e.preventDefault(); showSize(); return; }
  if (!cmd && !pinned && e.code==='KeyG') { showGuides = !showGuides; guides.hidden = true; return; }
  if (box.hidden) return;
  if (cmd) {
    if (e.code==='KeyE' && e.shiftKey && pinned && !editing) {
      e.preventDefault();
      return reviewText();
    }
    const shortcuts = {
      KeyA:()=>{ if (pinned && !editing) { clearColumn(); getSelection().selectAllChildren(words); } },
      KeyB:scan, KeyS:()=>$('#save').click(),
      KeyC:()=>{ if (selectedText()) copyText(selectedText()); else $('#copy').click(); },
      KeyE:()=>{ if (editing) pin(); else if (pinned) edit(); else { selectTool('arrow'); showToolbar(); } },
      KeyZ:()=>$(e.shiftKey?'#redo':'#undo').click(),
      Equal:()=>zoomTo(zoom*1.25), Minus:()=>zoomTo(zoom*.8), Digit0:()=>zoomTo(1)
    };
    if (shortcuts[e.code]) { e.preventDefault(); shortcuts[e.code](); return; }
  }
  if (e.key==='Delete' || e.key==='Backspace') $('#deleteMark').click();
  if (e.target.closest('button') && e.key==='Enter') return;
  if (e.key==='Enter') pin();
  const delta = {ArrowRight:[1,0],ArrowLeft:[-1,0],ArrowDown:[0,1],ArrowUp:[0,-1]}[e.key];
  if (!delta || pinned || markup.marks.length) return;
  e.preventDefault();
  const [dx,dy] = delta.map(v=>v*(e.ctrlKey?10:1)/density);
  const r = {...frame};
  if (e.altKey) { r.x+=dx; r.w-=dx; r.h+=dy; }
  else if (e.shiftKey) { r.w+=dx; r.y+=dy; r.h-=dy; }
  else { r.x+=dx; r.y+=dy; }
  if (r.x>=0 && r.y>=0 && r.w>=3 && r.h>=3 && r.x+r.w<=layout.W && r.y+r.h<=layout.H) capture(r);
});

const time = new Intl.DateTimeFormat(document.documentElement.lang,{hour:'2-digit',minute:'2-digit',hour12:false});
function tick() { $('.system time').textContent = time.format(new Date()); }
tick();
setInterval(tick,30000);
await Promise.all([$('#wall').decode(),$('#photo').decode()]);
new ResizeObserver(() => {
  layout = drawDesktop();
  reset();
}).observe(stage);
