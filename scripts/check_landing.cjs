// Run after build_landing.py with playwright-core available on NODE_PATH.
const {chromium} = require('playwright-core');
const fs = require('fs');
const assert = require('node:assert/strict');
const base = 'https://bookfort.app';
const live = process.argv.includes('--live');
const paths = [...fs.readFileSync('landing/sitemap.xml','utf8').matchAll(/<loc>(.*?)<\/loc>/g)].map(m=>new URL(m[1]).pathname);
const files = {'/':'landing/index.html','/privacy':'landing/privacy.html','/terms':'landing/terms.html'};
const ids = {}, links = [], titles = new Set(), errors = [];
(async()=>{
 const browser = await chromium.launch({channel:'chrome'});
 try {
  const p = await browser.newPage({reducedMotion:'reduce'});
  p.on('pageerror',e=>errors.push(e.message));
  p.on('response',r=>{if(r.status()>=400) errors.push(r.url())});
  if(!live) await p.route('**/*',r=>{
    const path = new URL(r.request().url()).pathname;
    if(files[path] || paths.includes(path)) return r.fulfill({path:files[path]||'build/landing'+path,contentType:'text/html; charset=utf-8'});
    return r.fulfill({path:'landing'+path});
  });
  for(const path of paths){
    const response = await p.goto(base+path);
    assert.equal(response.status(),200,path);
    assert((await response.body()).equals(fs.readFileSync(files[path]||'build/landing'+path)),path);
    assert.equal(await p.locator('[rel=canonical]').getAttribute('href'),base+path);
    assert.equal(await p.locator('h1').count(),1);
    titles.add(await p.title());
    await p.evaluate(async()=>{
      for(const s of document.querySelectorAll('script[type="application/ld+json"]')) JSON.parse(s.textContent);
      await document.fonts.ready;
      await Promise.all([...document.images].map(i=>{i.loading='eager';return i.decode()}));
    });
    ids[path] = await p.locator('[id]').evaluateAll(es=>es.map(e=>e.id));
    assert.equal(new Set(ids[path]).size,ids[path].length);
    links.push(...await p.locator('a').evaluateAll(es=>es.map(e=>e.href)));
    if(await p.locator('output').count()){
      for(let i=0;i<5;i++){
        const last = await p.locator('output').innerText();
        await p.locator('button').press('Enter');
        assert.notEqual(await p.locator('output').innerText(),last);
      }
    }
    if(path==='/story-planning-worksheet'){
      for(const val of ['', 'A fox & a <tree>']){
        await p.locator('textarea').first().fill(val);
        const pdf = await p.pdf({format:'Letter'});
        assert.equal((pdf.toString('latin1').match(/\/Type \/Page\b/g)||[]).length,1);
        assert.equal(await p.locator('label span').first().textContent(),val);
      }
    }
    for(const width of [320,390,768,1024,1440]){
      await p.setViewportSize({width,height:width===1024?768:600});
      assert.equal(await p.evaluate(()=>document.documentElement.scrollWidth),width,path+' '+width);
    }
  }
  assert.equal(titles.size,paths.length);
  for(const href of links){
    const u = new URL(href);
    if(u.origin===base)assert(ids[u.pathname]&&(!u.hash||ids[u.pathname].includes(u.hash.slice(1))),href);
  }
  for(const path of paths) assert(links.includes(base+path),path);
  assert.deepEqual(errors,[]);
  console.log(paths.length,'pages passed at 5 widths,',links.length,'links inspected');
 } finally {await browser.close()}
})();
