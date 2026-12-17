// Draw the sample windows and record glyph locations in the same coordinate system.
// The resulting bitmap is the only source for screenshots.
export const density = 2;
export const clamp = (v, min, max) => Math.max(min, Math.min(max, v));
export const $ = selector => document.querySelector(selector);
export function place(element, {x,y,w,h}) {
  Object.assign(element.style, {left:x+'px', top:y+'px', width:w+'px', height:h+'px'});
}

function measure(ctx,value,x,y,size) {
  const edges = [0];
  for (let i=1; i<=value.length; i++) edges.push(ctx.measureText(value.slice(0,i)).width);
  return {value,x,y,size,font:ctx.font,edges};
}

export function drawDesktop() {
  const screen = $('#screen');
  const W = screen.clientWidth, H = screen.clientHeight;
  const small = matchMedia("(max-width: 748px)").matches;
  const strings = screen.dataset;
  const text = [];
  screen.width = W * density;
  screen.height = H * density;
  const ctx = screen.getContext('2d');
  ctx.scale(density,density);
  const font = '-apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif';

  function rect(x,y,w,h,r,fill) {
    ctx.fillStyle = fill;
    ctx.beginPath();
    ctx.roundRect(x,y,w,h,r);
    ctx.fill();
  }

  function line(value,x,y,size,weight=400,color='#242427',limit=Infinity) {
    const style = () => weight+' '+size+'px '+font;
    ctx.font = style();
    if (ctx.measureText(value).width > limit) {
      size = Math.floor(size * limit / ctx.measureText(value).width);
      ctx.font = style();
    }
    ctx.fillStyle = color;
    ctx.textBaseline = 'middle';
    ctx.fillText(value,x,y);
    text.push(measure(ctx,value,x,y,size));
  }

  function cover(image,x,y,w,h,position) {
    const scale = Math.max(w/image.naturalWidth,h/image.naturalHeight);
    const sw = w/scale, sh = h/scale;
    ctx.drawImage(image,(image.naturalWidth-sw)*position,(image.naturalHeight-sh)/2,sw,sh,x,y,w,h);
  }

  function chrome(x,y,w,h) {
    ctx.save();
    ctx.shadowColor = '#13152855';
    ctx.shadowBlur = 48;
    ctx.shadowOffsetY = 16;
    rect(x,y,w,h,15,'white');
    ctx.restore();
    rect(x,y,w,44,[15,15,0,0],'#f7f7f8');
    for (const [i,fill] of ['#ff5e57','#ffbd2e','#28c841'].entries())
      rect(x+16+19*i,y+16,12,12,6,fill);
  }

  cover($('#wall'),0,0,W,H,.5);
  const w = small ? Math.min(W-32,470) : Math.min(640, Math.round(W*.49));
  const x = small ? Math.round((W-w)/2) : Math.round(W*.058);
  const y = small ? 18 : Math.max(20, Math.round((H-483)/2));
  const banner = small ? 101 : Math.min(155,Math.round(w*.29));
  const info = y + 44 + banner;
  const body = small ? 140 : 161;
  const inset = small ? 18 : 30;

  chrome(x,y,w,44+banner+body);
  const barX = x + (w < 380 ? 82 : 126);
  const barWidth = x+w-barX-18;
  rect(barX,y+9,barWidth,26,7,'#eaeaec');
  line('stay.example',barX+barWidth/2-37,y+22,13,500,'#55575b');
  if (w >= 380) {
    ctx.strokeStyle = '#96969a';
    ctx.lineWidth = 1.7;
    for (const sign of [-1,1]) {
      const dx = x+98+sign*11;
      ctx.beginPath();
      ctx.moveTo(dx,y+16);
      ctx.lineTo(dx+sign*6,y+22);
      ctx.lineTo(dx,y+28);
      ctx.stroke();
    }
  }
  cover($('#photo'),x,y+44,w,banner,.65);
  const left = x+inset;
  const valueX = x + Math.round(w * .43);
  const titleY = info+(small?31:36);
  line('Casa Marina',left,titleY,small?21:26,700);
  if (w > 375) line(strings.booking,x+w-inset-115,titleY,13,500,'#68686c',115);
  rect(left,titleY+22,w-inset*2,1,0,'#e3e3e6');
  const fields = [[strings.code,'CT-8274-9316'],[strings.stay,strings.date]];
  fields.forEach(([label,value],i) => {
    const cy = titleY+(small?45:49)+i*(small?32:36);
    line(label,left,cy,small?14:16,400,'#61646d',valueX-left-6);
    line(value,valueX,cy,small?16:18,590,'#181a20',x+w-inset-valueX);
  });
  const initial = {x:x+9,y:info+6,w:w-18,h:body-12};

  const nw = small ? w : Math.min(480, Math.round(W*.36));
  const nx = small ? x : W-nw-x;
  const ny = small ? 363 : Math.round((H-342)/2);
  const nh = small ? H-ny-18 : 260;
  const pad = small ? 19 : 24;
  chrome(nx,ny,nw,nh);
  rect(nx,ny+43,nw,1,0,'#e8e7e4');
  line('Aa',nx+nw-78,ny+22,16,500,'#656569');
  rect(nx+nw-39,ny+13,20,18,4,'#ffc635');
  rect(nx+nw-39,ny+19,20,11,[0,0,3,3],'#fff9db');
  line(strings.title,nx+pad,ny+73,small?20:23,670);
  line(strings.hint,nx+pad,ny+104,15,400,'#61646b',nw-pad*2);
  const note = {x:nx+pad,y:ny+128,w:nw-2*pad,h:nh-176};
  place($('#note'),note);
  place($('#insert'),{x:note.x,y:ny+nh-41,w:Math.min(note.w,174),h:31});
  return {W,H,initial,text,note,small};
}

// Copy the text area to the screenshot only when the capture intersects it.
export function drawNote(ctx,note) {
  const input = $('#note');
  ctx.save();
  ctx.beginPath();
  ctx.rect(note.x,note.y,note.w,note.h);
  ctx.clip();
  ctx.font = '16px ' + getComputedStyle(input).fontFamily;
  const lines = [];
  function write(value) {
    if (y >= note.y && y < note.y+note.h) {
      ctx.fillText(value,note.x,y);
      if (input.value) lines.push(measure(ctx,value,note.x,y,16));
    }
    y += 22;
  }
  ctx.fillStyle = input.value ? '#232326' : '#87878a';
  ctx.textBaseline = 'middle';
  let y = note.y+11-input.scrollTop;
  for (const row of (input.value || input.placeholder).split('\n')) {
    let line = '';
    for (const char of row) {
      if (ctx.measureText(line+char).width > note.w) {
        write(line);
        line = '';
      }
      line += char;
    }
    write(line);
    if (y > note.y+note.h+11) break;
  }
  ctx.restore();
  return lines;
}
