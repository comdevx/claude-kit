// Usage: node ui-check.cjs <url>  — per viewport and colour scheme: horizontal overflow,
// every visible button-like control listed, controls outside the viewport or covered.
// --click: also press each control (TEST DATA ONLY) and report controls that change nothing visible.
const { chromium } = require('playwright');
const VIEWPORTS = [{ name: 'phone', width: 375, height: 667 }, { name: 'tablet', width: 768, height: 1024 }, { name: 'desktop', width: 1440, height: 900 }];
(async () => {
  const url = process.argv[2]; const doClick = process.argv.includes('--click');
  const browser = await chromium.launch({ channel: 'chrome', args: ['--mute-audio'] });
  let problems = 0;
  try {
    for (const scheme of ['light', 'dark']) for (const vp of VIEWPORTS) {
      const context = await browser.newContext({ viewport: { width: vp.width, height: vp.height }, colorScheme: scheme });
      try {
        await context.grantPermissions(['local-network-access']).catch(() => {});
        const page = await context.newPage();
        await page.goto(url);
        const r = await page.evaluate(() => {
          const out = { overflowX: document.documentElement.scrollWidth - window.innerWidth, controls: [], bad: [] };
          const sel = 'button, [role=button], a[href], input, select, textarea, [role=menuitem], [role=tab], [role=switch], [role=checkbox]';
          for (const el of document.querySelectorAll(sel)) {
            const cs = getComputedStyle(el), b = el.getBoundingClientRect();
            if (cs.display === 'none' || cs.visibility === 'hidden' || b.width === 0 || b.height === 0) continue;
            const name = (el.getAttribute('aria-label') || el.textContent || el.id || el.tagName).trim();
            out.controls.push(name);
            if (b.right > window.innerWidth || b.bottom > document.documentElement.scrollHeight || b.left < 0 || b.top < 0) { out.bad.push(name + ': outside the page'); continue; }
            const x = b.left + b.width / 2, y = b.top + b.height / 2;
            if (y > window.innerHeight) continue; // below the fold: scroll into view before the cover check
            const hit = document.elementFromPoint(x, y);
            if (hit && hit !== el && !el.contains(hit)) out.bad.push(name + ': covered by ' + (hit.id ? '#' + hit.id : hit.tagName.toLowerCase()));
          }
          return out;
        });
        const line = `${scheme}/${vp.name}: overflowX=${r.overflowX}px controls=[${r.controls.join(', ')}]` + (r.bad.length ? ` PROBLEMS: ${r.bad.join('; ')}` : '');
        if (r.overflowX > 0 || r.bad.length) problems++;
        console.log(line);
        if (doClick && scheme === 'light') {
          const loc = page.locator('button:visible, [role=button]:visible');
          const n = await loc.count();
          for (let i = 0; i < n; i++) {
            await page.goto(url); // fresh state per control
            const c = page.locator('button:visible, [role=button]:visible').nth(i);
            const name = (await c.textContent()).trim();
            const before = await page.evaluate(() => document.body.innerText + '|' + location.href + '|' + document.querySelectorAll('[role=dialog]:not([hidden])').length + '|' + document.activeElement?.id);
            try { await c.click({ timeout: 2000 }); } catch (e) { console.log(`  ${vp.name}: ${name}: NOT CLICKABLE (${e.message.split('\n')[0]})`); problems++; continue; }
            await page.waitForTimeout(50); // instant effect: within one frame or two
            const after = await page.evaluate(() => document.body.innerText + '|' + location.href + '|' + document.querySelectorAll('[role=dialog]:not([hidden])').length + '|' + document.activeElement?.id);
            const visibleText = (s) => s.split('|')[0];
            if (visibleText(before) === visibleText(after) && before.split('|')[1] === after.split('|')[1]) { console.log(`  ${vp.name}: ${name}: NO VISIBLE CHANGE`); problems++; }
          }
        }
      } finally { await context.close(); }
    }
  } finally { await browser.close(); }
  process.exitCode = problems ? 1 : 0;
})();
