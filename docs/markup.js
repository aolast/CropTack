import { $, density as scale, clamp } from './workspace.js';

const canvas = $('#ink');
const ctx = canvas.getContext('2d');
const palette = $('#palette');
const strip = $('.strip');
const colors = ['#ff3b30','#ff9500','#ffcc00','#34c759','#007aff','#af52de','#ffffff','#000000'];
const widths = [2,3,5,8,12];
const tools = ['selectTool','rectangle','arrow','pen','textTool','number','mosaic','crop','picker'];
const state = {tool:null, marks:[], active:null, color:colors[0], width:5};
const lines = ['arrow','lineTool'], effects = ['mosaic','blur'];
const modes = {rectangle:'rectangle',arrow:'arrow',mosaic:'mosaic'};
function group(tool) {
  if (['rectangle','ellipseTool','redact'].includes(tool)) return 'rectangle';
  if (lines.includes(tool)) return 'arrow';
  if (effects.includes(tool)) return 'mosaic';
  return tool;
}
let effectShape = 'box', penShape = 'round', penColor = colors[0];
function brushShape() {
  if (state.tool==='pen') return penShape;
  return effects.includes(state.tool) ? effectShape : null;
}
let penSize = 5, effectSize = 32;
let history = [], future = [], editBackup = [], entry;
export const markup = state;

export function region({points,brush,width}) {
  const xs = points.map(p=>p.x), ys = points.map(p=>p.y);
  const x = Math.min(...xs), y = Math.min(...ys);
  const pad = brush ? width/(2*scale) : 0;
  return {x:x-pad,y:y-pad,w:Math.max(...xs)-x+2*pad,h:Math.max(...ys)-y+2*pad};
}

function renderMark(m) {
  const {x,y,w,h} = region(m);
  const a = m.points[0], b = m.points.at(-1);
  const unit = m.width / scale;
  ctx.lineWidth = unit;
  ctx.lineCap = ctx.lineJoin = 'round';
  ctx.strokeStyle = ctx.fillStyle = m.color;
  ctx.beginPath();
  if (m.brush) {
    if (m.tool==='pen') ctx.globalAlpha = m.alpha;
    else ctx.fillStyle = ctx.strokeStyle = effectPattern(m.tool);
    // Paint the entire stroke once so overlaps have a uniform opacity.
    if (m.brush==='square') {
      const r = unit/2;
      for (let i=1; i<m.points.length; ++i) {
        let a = m.points[i-1], b = m.points[i];
        if (a.x>b.x) [a,b] = [b,a];
        ctx.moveTo(a.x-r,a.y-r);
        if (a.y<=b.y) ctx.lineTo(a.x+r,a.y-r);
        else ctx.lineTo(b.x-r,b.y-r);
        ctx.lineTo(b.x+r,b.y-r);
        ctx.lineTo(b.x+r,b.y+r);
        if (a.y<=b.y) ctx.lineTo(b.x-r,b.y+r);
        else ctx.lineTo(a.x+r,a.y+r);
        ctx.lineTo(a.x-r,a.y+r);
        ctx.closePath();
      }
      ctx.fill();
    } else {
      ctx.moveTo(a.x,a.y);
      for (const p of m.points) ctx.lineTo(p.x,p.y);
      ctx.stroke();
    }
    return;
  }
  switch (m.tool) {
    case 'rectangle': ctx.strokeRect(x,y,w,h); break;
    case 'ellipseTool':
      ctx.ellipse(x+w/2,y+h/2,w/2,h/2,0,0,2*Math.PI);
      ctx.stroke(); break;
    case 'lineTool': case 'arrow':
      ctx.moveTo(a.x,a.y);
      m.points.slice(1).forEach(p=>ctx.lineTo(p.x,p.y));
      if (m.tool==='arrow') {
        const angle = Math.atan2(b.y-a.y,b.x-a.x);
        const length = Math.min(Math.hypot(w,h)*.5,unit*5);
        for (const theta of [angle-.46,angle+.46]) {
          ctx.moveTo(b.x,b.y);
          ctx.lineTo(b.x-length*Math.cos(theta),b.y-length*Math.sin(theta));
        }
      }
      ctx.stroke(); break;
    case 'textTool':
      ctx.font = '600 18px -apple-system,sans-serif';
      ctx.textBaseline = 'top';
      ctx.fillText(m.value,x,y); break;
    case 'number':
      ctx.arc(x,y,13,0,Math.PI*2);
      ctx.fill();
      ctx.fillStyle = 'white';
      ctx.textAlign = 'center';
      ctx.textBaseline = 'middle';
      ctx.font = '600 15px -apple-system,sans-serif';
      ctx.fillText(m.value,x,y); break;
    case 'redact':
      ctx.fillRect(x,y,w,h); break;
    case 'crop':
      ctx.strokeStyle = '#22cdf5';
      ctx.setLineDash([4,3]);
      ctx.strokeRect(x,y,w,h); break;
    case 'mosaic': case 'blur':
      ctx.fillStyle = effectPattern(m.tool);
      ctx.fillRect(x,y,w,h); break;
  }
}

// Sample the same grid for a brush and a rectangle. Cache it until the crop changes.
const patterns = new Map();
export function invalidatePatterns() { patterns.clear(); }
function effectPattern(tool) {
  if (patterns.has(tool)) return patterns.get(tool);
  const source = $('#snapshot');
  const grid = document.createElement('canvas');
  grid.width = Math.max(1,Math.round(source.width/(8*scale)));
  grid.height = Math.max(1,Math.round(source.height/(8*scale)));
  grid.getContext('2d').drawImage(source,0,0,grid.width,grid.height);
  const bitmap = document.createElement('canvas');
  bitmap.width = source.width;
  bitmap.height = source.height;
  const pixels = bitmap.getContext('2d');
  pixels.imageSmoothingEnabled = tool==='blur';
  pixels.drawImage(grid,0,0,bitmap.width,bitmap.height);
  const pattern = ctx.createPattern(bitmap,'no-repeat');
  pattern.setTransform(new DOMMatrix().scale(1/scale));
  patterns.set(tool,pattern);
  return pattern;
}

export function redraw() {
  ctx.setTransform(scale,0,0,scale,0,0);
  ctx.clearRect(0,0,canvas.width,canvas.height);
  for (const mark of state.marks) {
    ctx.save();
    renderMark(mark);
    ctx.restore();
  }
  $('#undo').disabled = !history.length;
  $('#redo').disabled = !future.length;
  $('#deleteMark').disabled = !state.active;
  $('.stage').classList.toggle('marked',!!state.marks.length);
}
function remember() {
  history.push(structuredClone(state.marks));
  if (history.length>50) history.shift();
  future = [];
}
function restore(from,to) {
  if (!from.length) return;
  to.push(state.marks);
  state.marks = from.pop();
  state.active = null;
  redraw();
}
$('#undo').onclick = () => restore(history,future);
$('#redo').onclick = () => restore(future,history);
$('#deleteMark').onclick = () => {
  if (!state.active) return;
  remember();
  state.marks = state.marks.filter(m=>m!==state.active);
  state.active = null;
  redraw();
};
export function resetMarks() {
  entry?.remove();
  entry = null;
  state.marks = [];
  history = [];
  future = [];
  strip.scrollLeft = 0;
  selectTool(null);
  redraw();
}
export function beginEdit() {
  editBackup = structuredClone(state.marks);
  selectTool(state.marks.length?'selectTool':'arrow');
}
export function cancelEdit() {
  resetMarks();
  state.marks = editBackup;
  redraw();
}

function paletteState() {
  const tool = state.tool, pen = tool==='pen', effect = effects.includes(tool);
  const shape = brushShape();
  const brush = shape && shape!=='box';
  for (const button of palette.querySelectorAll('[data-mode]')) {
    const mode = button.dataset.mode;
    button.hidden = group(mode)!==group(tool);
    button.setAttribute('aria-pressed',String(mode===tool));
  }
  for (const button of palette.querySelectorAll('[data-shape]')) {
    button.hidden = !effect && (!pen || button.dataset.shape==='box');
    button.setAttribute('aria-pressed',String(button.dataset.shape===shape));
  }
  $('#diameter').hidden = !brush;
  $('#diameter').value = pen ? penSize : effectSize;
  $('#alphaControl').hidden = !pen;
  $('#opacity').title = $('#opacity').getAttribute('aria-label')+' · '+$('#opacity').value+'%';
  for (const b of palette.querySelectorAll('[data-width],output')) b.hidden = effect || pen;
  for (const b of palette.querySelectorAll('[data-color],#custom')) b.hidden = effect;
  const color = pen ? penColor : state.color;
  for (const b of palette.querySelectorAll('[role=radio]')) {
    b.setAttribute('aria-checked',String(b.dataset.color===color || Number(b.dataset.width)===state.width));
  }
  $('output').textContent = palette.dataset.px.replace('%@',state.width);
  $('#custom').value = color;
}
function change(key,value) {
  if (state.tool==='pen' && key==='color') {
    penColor = value;
  } else state[key] = value;
  if (state.active) {
    remember();
    state.active[key] = value;
    redraw();
  }
  paletteState();
}

for (const color of colors) {
  const b = document.createElement('button');
  b.style.background = b.dataset.color = b.title = color;
  b.setAttribute('role','radio');
  b.onclick = () => change('color',color);
  palette.append(b);
}
const custom = document.createElement('input');
custom.type = 'color';
custom.id = 'custom';
custom.title = palette.dataset.color;
custom.onchange = () => change('color',custom.value);
palette.append(custom);
for (const width of widths) {
  const b = document.createElement('button');
  b.setAttribute('role','radio');
  b.dataset.width = width;
  b.title = palette.dataset.px.replace('%@',width);
  b.style.setProperty('--dot',width+'px');
  b.onclick = () => change('width',width);
  palette.append(b);
}
palette.append(document.createElement('output'));

export function selectTool(tool) {
  $('#brushTip').hidden = true;
  state.tool = tool;
  state.active = null;
  $('#selection').classList.toggle('drawing',Boolean(tool));
  for (const key of tools) $('#'+key).setAttribute('aria-pressed',String(group(tool)===key));
  palette.hidden = !tool || ['selectTool','picker','crop'].includes(tool);
  paletteState();
  redraw();
}

export function setupTools(update) {
  for (const key of tools) $('#'+key).onclick = () => {
    selectTool(key===group(state.tool) ? null : (modes[key] || key));
    update();
  };
  for (const b of palette.querySelectorAll('[data-mode]')) b.onclick = () => {
    const mode = b.dataset.mode;
    modes[group(mode)] = mode;
    $('#'+group(mode)).replaceChildren(b.firstElementChild.cloneNode(true));
    selectTool(mode);
    update();
  };
  for (const b of palette.querySelectorAll('[data-shape]')) b.onclick = () => {
    if (state.tool==='pen') penShape = b.dataset.shape;
    else effectShape = b.dataset.shape;
    paletteState();
    update();
  };
  $('#opacity').onchange = e => {
    e.target.value = clamp(Math.round(Number(e.target.value)),1,100);
    paletteState();
  };
  for (const field of [$('#diameter'),$('#opacity')]) {
    field.onwheel = e => {
      e.preventDefault();
      field.value = Number(field.value)-Math.sign(e.deltaY)*(e.shiftKey?5:1);
      field.onchange(e);
    };
    field.onkeydown = e => { if (e.key==='Enter') field.blur(); };
  }
  $('#diameter').onchange = e => {
    const size = clamp(Math.round(Number(e.target.value)),1,256);
    if (state.tool==='pen') penSize = size;
    else effectSize = size;
    e.target.value = size;
  };
  const box = $('#selection');
  const outline = document.createElement('div');
  outline.id = 'brushTip';
  outline.hidden = true;
  box.append(outline);
  box.addEventListener('pointermove', e => {
    const shape = brushShape();
    outline.hidden = !shape || shape==='box' || e.pointerType==='touch';
    if (outline.hidden) return;
    const size = Math.max(1,Number($('#diameter').value)/scale);
    const rect = box.getBoundingClientRect();
    const zoom = rect.width/box.offsetWidth;
    Object.assign(outline.style,{width:size+'px',height:size+'px',borderRadius:shape==='round'?'50%':'0',
      left:(e.clientX-rect.left)/zoom+'px',top:(e.clientY-rect.top)/zoom+'px'});
  });
  box.onpointerleave = () => outline.hidden = true;
  const page = by => strip.scrollBy({left:by*strip.clientWidth});
  $('#previousTools').onclick = () => page(-1);
  $('#nextTools').onclick = () => page(1);
  strip.onwheel = e => {
    e.preventDefault();
    strip.scrollLeft += e.deltaX || Math.sign(e.deltaY)*30;
  };
  strip.onscroll = () => {
    $('#previousTools').disabled = strip.scrollLeft<1;
    $('#nextTools').disabled = strip.scrollLeft+strip.clientWidth>=strip.scrollWidth-1;
  };
}

function addText(point) {
  const field = document.createElement('input');
  entry = field;
  field.id = 'entry';
  field.setAttribute('aria-label',$('#textTool').title);
  Object.assign(field.style,{left:point.x+'px',top:point.y+'px',font:'600 18px -apple-system,sans-serif',
    color:state.color,width:Math.max(60,canvas.clientWidth-point.x)+'px'});
  $('#selection').append(field);
  field.onkeydown = event => {
    if (event.key==='Escape') field.value = '';
    if (['Escape','Enter'].includes(event.key)) field.blur();
    event.stopPropagation();
  };
  field.onblur = () => {
    if (field.value.trim()) {
      remember();
      state.marks.push({tool:'textTool',points:[point],value:field.value,color:state.color,width:state.width});
      redraw();
    }
    field.remove();
    entry = null;
  };
  field.focus();
}

// Return a drag handler for one edit. All points are local to the bitmap.
export function beginMark(point) {
  const {tool,color,width} = state;
  if (tool==='textTool') { addText(point); return; }
  if (tool==='selectTool') {
    const target = state.marks.findLast(mark=>{
      const {x,y,w,h} = region(mark);
      return point.x>=x-10 && point.y>=y-10 && point.x<=x+w+10 && point.y<=y+h+10;
    });
    state.active = target;
    redraw();
    if (!target) return;
    remember();
    const origin = target.points;
    const duplicate = structuredClone(target);
    return (p,event) => {
      let dx = p.x-point.x, dy = p.y-point.y;
      if (event.shiftKey) {
        if (Math.abs(dx)>Math.abs(dy)) dy = 0;
        else dx = 0;
      }
      if (event.altKey && state.active===target) {
        target.points = origin;
        state.marks.push(duplicate);
        state.active = duplicate;
      } else if (!event.altKey && state.active===duplicate) {
        state.marks.pop();
        state.active = target;
      }
      state.active.points = origin.map(v=>({x:v.x+dx,y:v.y+dy}));
      redraw();
    };
  }
  remember();
  const m = {tool,color,width,points:[point,point]};
  const shape = brushShape();
  if (shape && shape!=='box') {
    m.brush = shape;
    m.width = clamp(Number($('#diameter').value),1,256);
    m.alpha = clamp(Number($('#opacity').value),1,100)/100;
    m.color = penColor;
  }
  if (tool==='number') m.value = String(1+state.marks.filter(m=>m.tool==='number').length);
  state.marks.push(m);
  redraw();
  const samples = [point];
  return (p,event) => {
    const freehand = !!m.brush;
    if (freehand) samples.push(p);
    let dx = p.x-point.x, dy = p.y-point.y;
    if (event.shiftKey && (freehand || lines.includes(tool))) {
      const angle = Math.round(Math.atan2(dy,dx)/(Math.PI/4))*Math.PI/4;
      const length = dx*Math.cos(angle)+dy*Math.sin(angle);
      dx = length*Math.cos(angle);
      dy = length*Math.sin(angle);
    } else if (event.shiftKey && (group(tool)==='rectangle' || tool==='crop')) {
      const side = Math.min(Math.abs(dx),Math.abs(dy));
      dx = Math.sign(dx)*side;
      dy = Math.sign(dy)*side;
    }
    const start = event.altKey && group(tool)==='rectangle' ? {x:point.x-dx,y:point.y-dy} : point;
    if (tool!=='number') m.points = freehand && !event.shiftKey ? samples : [start,{x:point.x+dx,y:point.y+dy}];
    redraw();
  };
}
