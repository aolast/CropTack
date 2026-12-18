// Exercise the real browser downloads, including redirect and attachment behavior.
const { chromium } = require('playwright');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const tag = process.env.GITHUB_REF_NAME;
assert.match(tag, /^v\d+\.\d+\.\d+$/);
const file = 'CropTack-' + tag.slice(1) + '-arm64.dmg';
const url = 'https://github.com/aolast/CropTack/releases/download/' + tag + '/' + file;
const expected = fs.readFileSync('.build/live/' + file + '.sha256', 'utf8').split(' ')[0];
(async () => {
  const browser = await chromium.launch({channel: 'chrome'});
  try {
    for (const [lang, locale, width] of [['zh','zh-Hans',1440], ['en','en',390]]) {
      const page = await browser.newPage({locale, viewport: {width, height: 900}});
      // Require the generated fallback to work without a live GitHub API response.
      await page.route('https://api.github.com/**', route => route.abort());
      await page.goto('https://aolast.github.io/CropTack/?lang=' + lang + '&release=' + tag);
      const link = page.locator('html[lang="' + locale + '"] #download[download]');
      assert.equal(await link.getAttribute('href'), url);
      const before = page.url();
      const [download] = await Promise.all([page.waitForEvent('download'), link.click()]);
      assert.equal(await download.failure(), null);
      assert.equal(download.suggestedFilename(), file);
      const hash = crypto.createHash('sha256').update(fs.readFileSync(await download.path())).digest('hex');
      assert.equal(hash, expected);
      assert.equal(page.url(), before);
      console.log(locale, file, 'verified without navigation');
      await page.close();
    }
  } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
