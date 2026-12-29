// Load the package's LuCI pages with LuCI's own JavaScript from the router and see that they fill
// in, without a browser. Used by owrt-pkg.sh when JSDOM is set.
//   JSDOM=/dir/node_modules/jsdom node luci-pages.js SESSION-ID
const { JSDOM, CookieJar, VirtualConsole } = require(process.env.JSDOM);
const [,, sid] = process.argv; const base = 'http://192.168.31.1';
const sleep = ms => new Promise(r => setTimeout(r, ms));
(async () => {
  for (const [page, want] of [['overview', /已连接/], ['settings', /与 PassWall2 共存/], ['log', /(WARN|INFO) /]]) {
    const jar = new CookieJar(); jar.setCookieSync('sysauth_http=' + sid + '; path=/', base);
    const errs = []; const vc = new VirtualConsole();
    vc.on('jsdomError', e => { if (!/Not implemented|css|stylesheet/i.test(e.message)) errs.push(e.message.slice(0, 200)); });
    vc.on('error', (...a) => errs.push(a.map(String).join(' ').slice(0, 200)));
    const dom = await JSDOM.fromURL(base + '/cgi-bin/luci/admin/services/tsrsd/' + page, {
      cookieJar: jar, runScripts: 'dangerously', resources: 'usable', pretendToBeVisual: true, virtualConsole: vc,
      beforeParse(w) { w.scrollTo = () => {}; w.matchMedia = () => ({ matches: false, addListener() {}, addEventListener() {} });
        w.IntersectionObserver = class { observe() {} disconnect() {} unobserve() {} }; w.CSS = { escape: s => s };
        w.TextEncoder = TextEncoder; w.TextDecoder = TextDecoder; } });
    let text = '';
    for (let i = 0; i < 40; i++) { await sleep(250); const v = dom.window.document.querySelector('#view'); text = v ? v.textContent + [...v.querySelectorAll("textarea")].map(t => t.value).join(" ") : ""; if (want.test(text)) break; }
    console.log((want.test(text) && !errs.length ? 'PASS' : 'FAIL') + '  jsdom page ' + page + ': ' + text.replace(/\s+/g, ' ').trim().slice(0, 260));
    for (const e of errs.slice(0, 5)) console.log('      js error: ' + e);
    dom.window.close();
  }
  process.exit(0);
})();
