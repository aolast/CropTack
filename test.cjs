// Start the local server as described in README.md, then run with Playwright.
const { chromium } = require('playwright');
const assert = require('node:assert/strict');

async function checkCapture(page) {
  const mismatch = await page.evaluate(() => {
    const frame = document.querySelector('#selection');
    const snap = document.querySelector('#snapshot');
    const screen = document.querySelector('#screen');
    const ratio = screen.width / screen.clientWidth;
    const x = Math.round(parseFloat(frame.style.left) * ratio);
    const y = Math.round(parseFloat(frame.style.top) * ratio);
    const pixels = (canvas, x, y) => canvas.getContext('2d').getImageData(x, y, snap.width, snap.height).data;
    const expected = pixels(screen, x, y);
    return pixels(snap, 0, 0).findIndex((value, index) => value !== expected[index]);
  });
  assert.equal(mismatch, -1, 'Screenshot pixels must match the selected area');
}

async function check(browser, locale, width) {
  const page = await browser.newPage({locale, viewport: {width, height:900}, reducedMotion:'reduce'});
  page.setDefaultTimeout(10000);
  // Keep the test independent of system clipboard permissions and contents.
  await page.addInitScript(() => {
    Object.defineProperty(navigator, 'clipboard', { value: { writeText: async value => window.copied = value } });
  });
  const offline = locale.startsWith('zh');
  const version = width < 380 ? '0.1.0' : '1.2.3';
  await page.route('https://api.github.com/repos/aolast/CropTack/releases/latest', route =>
    offline ? route.fulfill({status:403}) : route.fulfill({json:{
      tag_name:'v'+version, assets:[
        { name:'CropTack-'+version+'-arm64.dmg.sha256', state:'uploaded', size:91 },
        { name:'CropTack-'+version+'-arm64.dmg', state:'uploaded', size:123 }
      ]
    }}));
  await page.goto(process.env.SITE || 'http://127.0.0.1:8613/', {waitUntil:'commit'});
  await page.waitForSelector('#size');
  assert.equal(await page.locator('html').getAttribute('lang'), locale.startsWith('zh')?'zh-Hans':'en');
  const link = page.locator('#download[download]');
  if (!offline && version==='1.2.3') await page.waitForSelector('#download[href$="v1.2.3/CropTack-1.2.3-arm64.dmg"]');
  assert.match(await link.getAttribute('href'),
    /^https:\/\/github\.com\/aolast\/CropTack\/releases\/download\/v(\d+\.\d+\.\d+)\/CropTack-\1-arm64\.dmg$/);
  if (offline || version==='0.1.0') {
    const template = require('node:fs').readFileSync(__dirname+'/template.html','utf8');
    assert.equal(await link.getAttribute('href'),template.match(/id="download"[^>]*href="([^"]+)"/)[1]);
  }
  const before = page.url();
  await page.route('https://github.com/aolast/CropTack/releases/download/**', route =>
    route.fulfill({headers:{'Content-Disposition':'attachment; filename="CropTack.dmg"'},body:'test'}));
  const [download] = await Promise.all([page.waitForEvent('download'), link.click()]);
  assert.equal(await download.failure(), null);
  assert.equal(page.url(),before);
  for (const action of ['#try','#try','#reset']) {
    await page.click(action);
    await checkCapture(page);
  }
  // Exercise the default shortcut and the grouped tools in the simulated desktop.
  await page.keyboard.press('Alt+a');
  await page.waitForSelector('.stage.capturing');
  await page.click('#reset');
  const stage = await page.locator('.stage').boundingBox();
  const toolbar = await page.locator('#toolbar').boundingBox();
  assert.ok(toolbar.x>=stage.x && toolbar.x+toolbar.width<=stage.x+stage.width);
  const fixed = await page.locator('#undo').boundingBox();
  for (const [selector, option] of [
    ['#rectangle','[data-mode=ellipseTool]'], ['#arrow','[data-mode=lineTool]'],
    ['#pen','#diameter'], ['#pen','[data-shape=square]'], ['#mosaic','[data-shape=square]'],
    ['#mosaic','[data-shape=round]']
  ]) {
    await page.click(selector);
    await page.click(option);
    if (selector==='#pen') {
      assert.ok(await page.locator('[data-mode=mosaic]').isHidden());
      assert.ok(await page.locator('[data-shape=box]').isHidden());
    }
    if (option==='#diameter') {
      assert.equal(await page.inputValue('#opacity'),'100');
      await page.fill(option,'40');
      await page.locator(option).blur();
      await page.fill('#opacity','37');
      const opacity = page.locator('#opacity');
      await opacity.dispatchEvent('wheel',{deltaY:1,shiftKey:true});
      assert.equal(await opacity.inputValue(),'37','preserve the input draft');
      await opacity.blur();
      await opacity.dispatchEvent('wheel',{deltaY:1,shiftKey:true});
      assert.equal(await page.inputValue('#opacity'),'32');
    }
    assert.equal((await page.locator('#undo').boundingBox()).x, fixed.x);
    const box = await page.locator('#selection').boundingBox();
    await page.mouse.move(box.x+20,box.y+28);
    if (selector==='#pen') {
      await page.waitForSelector('#brushTip');
      assert.equal(await page.locator('#brushTip').evaluate(t => t.style.borderRadius),option==='#diameter'?'50%':'0px');
      const selection = page.locator('#selection');
      const wheel = init => selection.dispatchEvent('wheel',{clientX:box.x+20,clientY:box.y+28,...init});
      await wheel({deltaY:-1,shiftKey:true});
      await wheel({deltaY:1,deltaX:8});
      assert.equal(await page.inputValue('#diameter'),'45');
      await wheel({deltaY:1,shiftKey:true});
      await wheel({deltaY:1,ctrlKey:true});
      assert.equal(await page.inputValue('#opacity'),'31');
      await wheel({deltaY:-1,metaKey:true});
      const tipColor = await page.locator('#brushTip').evaluate(t=>getComputedStyle(t).backgroundColor);
      assert.match(tipColor,/^rgba\(255, 59, 48, 0\.32\d*\)$/);
      await page.keyboard.down('Shift');
    }
    await page.mouse.down();
    await page.mouse.move(box.x+85,box.y+60,{steps:10});
    if (selector==='#pen') {
      await page.locator('#selection').dispatchEvent('wheel',{deltaY:-1,buttons:1});
      assert.equal(await page.inputValue('#diameter'),'40');
      await page.keyboard.up('Shift');
      await page.mouse.move(box.x+100,box.y+30,{steps:5});
    }
    await page.mouse.up();
    if (selector==='#pen') {
      // The diagonal survives resuming freehand in the same stroke.
      assert.equal(await page.locator('#ink').evaluate(c=>c.getContext('2d').getImageData(120,136,1,1).data[3]),82);
    }
    const hasInk = () => page.locator('#ink').evaluate(c =>
      c.getContext('2d').getImageData(0,0,c.width,c.height).data.some(v => v>0));
    assert.ok(await hasInk(),selector+' '+option);
    await page.click('#undo');
    assert.ok(!await hasInk());
    await page.click(selector);
  }
  await page.click('#number');
  await page.click('#swatch');
  await page.waitForSelector('#colors:popover-open [aria-checked=true]:focus');
  await page.keyboard.press('ArrowRight');
  await page.keyboard.press('Enter');
  assert.match(await page.locator('#swatch').getAttribute('aria-label'),/#ff9500$/);
  await page.click('#swatch');
  await page.keyboard.press('Escape');
  await page.waitForSelector('#colors',{state:'hidden'});
  await page.click('[data-badge=Outline]');
  await page.click('[data-format=Uppercase]');
  const frame = await page.locator('#selection').boundingBox();
  await page.mouse.click(frame.x+35,frame.y+35);
  const marker = await page.evaluate(async () => {
    const desktop = document.querySelector('script[src^="desktop.js"]').src;
    const {markup} = await import(desktop.replace('desktop.js','markup.js'));
    return markup.marks.at(-1);
  });
  assert.equal(marker.value,'A');
  assert.equal(marker.badge,'Outline');
  await page.click('#undo');
  await page.click('#reset');
  await page.keyboard.press('ArrowLeft');
  await checkCapture(page);
  const rect = await page.locator('#selection').boundingBox();
  await page.mouse.move(rect.x+30,rect.y+35);
  await page.mouse.down();
  await page.mouse.move(rect.x+42,rect.y+10,{steps:12});
  assert.ok(await page.locator('#guides').isVisible());
  assert.ok(await page.locator('#guides canvas').evaluate(canvas=>{
    const [r,g,b] = canvas.getContext('2d').getImageData(68,25,1,1).data;
    return b>r+80 && b>g;
  }), 'Pixel magnifier crosshair');
  await page.mouse.up();
  await checkCapture(page);
  await page.click('#pin');
  await checkCapture(page);
  const word = page.locator('#words span').filter({hasText:'CT-'});
  const r = await word.boundingBox();
  const date = await page.locator('#words span').last().boundingBox();
  const startX = r.x-2, startY = r.y-1;
  await page.keyboard.down('Meta');
  await page.mouse.move(startX,startY);
  await page.mouse.down();
  await page.mouse.move(Math.max(r.x+r.width,date.x+date.width)+1,date.y+date.height,{steps:5});
  await page.mouse.up();
  await page.keyboard.up('Meta');
  assert.equal(await page.locator('#column b').count(),2);
  await page.keyboard.press('Meta+c');
  const expected = 'CT-8274-9316\n'+await page.locator('#words span').last().textContent();
  assert.equal(await page.evaluate(()=>window.copied),expected);
  await page.keyboard.down('Meta');
  await page.mouse.move(startX,startY);
  await page.mouse.down();
  await page.mouse.move(r.x+r.width/2,r.y+r.height);
  await page.keyboard.up('Meta');
  assert.equal(await page.locator('#column .marquee').count(),1);
  await page.keyboard.press('Escape');
  await page.mouse.up();
  await page.keyboard.press('Meta+Shift+e');
  assert.equal(await page.inputValue('#draft'),expected);
  await page.keyboard.press('Escape');
  await page.waitForSelector('#review',{state:'hidden'});
  await page.mouse.move(r.x+1,r.y+10);
  await page.mouse.down();
  await page.mouse.move(r.x+r.width-1,r.y+10,{steps:10});
  await page.mouse.up();
  await page.keyboard.press('Meta+c');
  assert.equal(await page.evaluate(()=>window.copied),'CT-8274-9316');
  await page.keyboard.press('Meta+Shift+e');
  assert.equal(await page.inputValue('#draft'),'CT-8274-9316');
  await page.fill('#draft','discard');
  await page.keyboard.press('Escape');
  await page.waitForSelector('#review',{state:'hidden'});
  assert.equal(await page.evaluate(()=>window.copied),'CT-8274-9316');
  await word.click({button:'right'});
  await page.click('[data-act=review]');
  await page.fill('#draft','Booking\nCT-8274-9316');
  await page.click('#joinLines');
  assert.equal(await page.inputValue('#draft'),'Booking CT-8274-9316');
  await page.keyboard.press('Enter');
  await page.waitForSelector('#review',{state:'hidden'});
  assert.equal(await page.evaluate(()=>window.copied),'Booking CT-8274-9316');
  await checkCapture(page);
  await page.click('#insert');
  assert.equal(await page.inputValue('#note'),'Booking CT-8274-9316');
  await page.click('#recordDemo summary');
  const switches = page.locator('#recordDemo button');
  const states = () => switches.evaluateAll(list => list.map(b => b.getAttribute('aria-pressed')));
  assert.deepEqual(await states(), ['false', 'false', 'false']);
  await page.click('#demoMic');
  await page.click('#demoAudio');
  await page.click('#demoMic');
  await page.click('#demoCover');
  assert.deepEqual(await states(), ['false', 'true', 'true']);
  assert.equal(await page.locator('video').evaluate(v => getComputedStyle(v).filter), 'brightness(0)');
  assert.ok(await page.locator('#recordDemo').evaluate(d => d.scrollWidth <= d.clientWidth));
  await page.keyboard.press('Escape');
  await page.waitForSelector('video:not(.covered)');
  assert.deepEqual(await states(), ['false', 'false', 'false']);
  // Use the bundled clip to mark, preview and reset a range without recording.
  // Python's local server lacks byte ranges. Give Chrome a seekable copy.
  await page.locator('video').evaluate(async video => {
    const clip = await (await fetch(video.src)).blob();
    video.src = URL.createObjectURL(clip);
  });
  await page.waitForFunction(() => document.querySelector('video').seekable.length > 0);
  await page.click('#trim summary');
  const fullRange = await page.textContent('#interval');
  const seek = async seconds => {
    await page.locator('video').evaluate((video, time) => { video.currentTime = time; }, seconds);
    await page.waitForFunction(() => !document.querySelector('video').seeking);
  };
  await seek(0.3);
  await page.keyboard.press('i');
  await seek(0.9);
  await page.click('#markOut');
  assert.match(await page.textContent('#interval'), /0\.3.+0\.9/);
  await page.click('#playRange');
  await page.waitForFunction(() => {
    const video = document.querySelector('video');
    return video.paused && video.loop && video.currentTime >= 0.89;
  });
  assert.ok(await page.locator('video').evaluate(video => video.currentTime < 1.5));
  await page.click('#resetRange');
  assert.equal(await page.textContent('#interval'), fullRange);
  assert.ok(await page.locator('#trim').evaluate(trim => trim.scrollWidth <= trim.clientWidth));
  await page.keyboard.press('Escape');
  assert.equal(await page.locator('#trim').evaluate(trim => trim.open), false);
  await page.close();
  console.log(locale, width, 'PASS');
}

(async () => {
  const browser = await chromium.launch({channel:'chrome'});
  try {
    await check(browser,'zh-CN',1440);
    await check(browser,'en-US',390);
    await check(browser,'en-US',320);
  } finally {
    await browser.close();
  }
})().catch(error => { console.error(error); process.exitCode = 1; });
