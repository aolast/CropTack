import { $, density as scale, clamp } from './workspace.js';

const canvas = $('#ink');
const ctx = canvas.getContext('2d');
const palette = $('#palette');
const strip = $('.strip');
const colors = ['#ff3b30','#ff9500','#ffcc00','#34c759','#007aff','#af52de','#ffffff','#000000'];
const widths = [2,3,5,8,12];
const tools = ['selectTool','rectangle','ellipseTool','lineTool','arrow','pen','textTool','highlight','number','redact','mosaic','blur','crop','picker'];
const state = {tool:null, marks:[], active:null, color:colors[0], width:5};
let history = [], future = [], editBackup = [], entry;
export const markup = state;

export function region({points}) {
  const xs = points.map(p=>p.x), ys = points.map(p=>p.y);
  const x = Math.min(...xs), y = Math.min(...ys);
  return {x,y,w:Math.max(...xs)-x,h:Math.max(...ys)-y};
}

function renderMark(m) {
  const {x,y,w,h} = region(m);
  const a = m.points[0], b = m.points.at(-1);
  const unit = m.width / scale;
  ctx.lineWidth = unit;
  ctx.lineCap = ctx.lineJoin = 'round';
  ctx.strokeStyle = ctx.fillStyle = m.color;
  ctx.beginPath();
  switch (m.tool) {
    case 'rectangle': ctx.strokeRect(x,y,w,h); break;
    case 'ellipseTool':
      ctx.ellipse(x+w/2,y+h/2,w/2,h/2,0,0,2*Math.PI);
      ctx.stroke(); break;
    case 'lineTool': case 'pen': case 'arrow':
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
    case 'highlight': case 'redact':
      if (m.tool==='highlight') ctx.globalAlpha = .32;
      ctx.fillRect(x,y,w,h); break;
    case 'crop':
      ctx.strokeStyle = '#22cdf5';
      ctx.setLineDash([4,3]);
      ctx.strokeRect(x,y,w,h); break;
    case 'mosaic': case 'blur': {
      if (!w || !h) break;
      const buffer = document.createElement('canvas');
      buffer.width = Math.max(1,Math.round(w/8));
      buffer.height = Math.max(1,Math.round(h/8));
      buffer.getContext('2d').drawImage($('#snapshot'),x*scale,y*scale,w*scale,h*scale,0,0,buffer.width,buffer.height);
      ctx.imageSmoothingEnabled = m.tool==='blur';
      ctx.drawImage(buffer,x,y,w,h);
      break;
    }
  }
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
  for (const b of palette.querySelectorAll('button')) {
    b.setAttribute('aria-checked',String(b.dataset.color===state.color || Number(b.dataset.width)===state.width));
  }
  $('output').textContent = palette.dataset.px.replace('%@',state.width);
  $('#custom').value = state.color;
}
function change(key,value) {
  state[key] = value;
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
  state.tool = tool;
  state.active = null;
  $('#selection').classList.toggle('drawing',Boolean(tool));
  for (const key of tools) $('#'+key).setAttribute('aria-pressed',String(tool===key));
  palette.hidden = !tool || ['selectTool','picker','crop','blur','mosaic'].includes(tool);
  paletteState();
  redraw();
}

export function setupTools(update) {
  for (const key of tools) $('#'+key).onclick = () => {
    selectTool(key===state.tool ? null : key);
    update();
  };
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
    return p => {
      target.points = origin.map(v=>({x:v.x+p.x-point.x,y:v.y+p.y-point.y}));
      redraw();
    };
  }
  remember();
  const m = {tool,color,width,points:[point,point]};
  if (tool==='number') m.value = String(1+state.marks.filter(m=>m.tool==='number').length);
  state.marks.push(m);
  redraw();
  return p => {
    if (tool==='pen') m.points.push(p);
    else if (tool!=='number') m.points[1]=p;
    redraw();
  };
}
