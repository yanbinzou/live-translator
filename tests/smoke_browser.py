"""Local browser smoke tests. No Google requests, no mic emulation or live claim."""
from pathlib import Path
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    browser=p.chromium.launch(executable_path="/usr/bin/chromium", headless=True)
    page=browser.new_page()
    failures=[]
    page.on("pageerror",lambda e:failures.append(str(e)))
    page.goto((Path(__file__).resolve().parents[1]/"probe/Live_Translator_Phase0.html").as_uri())
    assert page.title()=="Live Translator · Phase 0 真实接口验证"
    page.locator("#start").click()
    assert "请输入 Key" in page.locator("#status").inner_text()
    assert page.locator("#key").get_attribute("type")=="password"
    assert not page.locator("#direct").is_checked()
    sizes=page.evaluate("""() => [48000,44100].map(rate=>{
      let n=0, r=new Resampler(rate); r.feed(new Float32Array(rate), b=>{if(b.length!==3200)throw Error('size');n++});return n;
    })""")
    assert sizes==[10,10], sizes
    packed=page.evaluate("""() => [...frame([0,1,-1])]""")
    assert packed==[0,0,255,127,1,128],packed
    assert not failures,failures
    print("PASS browser UI, key masking, no direct fallback, missing-key validation, 48k/44.1k 10 frames/sec, little-endian packing.")
    print("Local file secure context:",page.evaluate("isSecureContext"),"microphone API exposed:",page.evaluate("!!navigator.mediaDevices?.getUserMedia"))
    browser.close()
