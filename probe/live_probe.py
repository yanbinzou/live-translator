"""Live Translator Phase 0: real Google WebSocket file PCM probe; no backend."""
import argparse
import asyncio
import base64
import datetime
import getpass
import json
import math
import ssl
import struct
import sys
import urllib.error
import urllib.parse
import urllib.request
import wave
from pathlib import Path

MODEL = "models/gemini-4-live-translate"
HOST = "generativelanguage.googleapis.com"
BASE = f"wss://{HOST}/ws/google.ai.generativelanguage.v1beta.GenerativeService."
RATE_IN = 16000
RATE_OUT = 24000
CHUNK = 3200
LANGUAGES = ("zh-Hans", "zh-Hant", "en", "ja")
MAX_SECONDS = 20

class ProbeError(Exception):
    pass

def setup(lang):
    if lang not in LANGUAGES:
        raise ProbeError("Unsupported probe language")
    return {"model": MODEL, "inputAudioTranscription": {}, "outputAudioTranscription": {},
            "generationConfig": {"responseModalities": ["AUDIO"],
                                 "translationConfig": {"targetLanguageCode": lang,
                                                       "echoTargetLanguage": False}}}

def audio_message(chunk):
    if not chunk or len(chunk) > CHUNK or len(chunk) % 2:
        raise ProbeError("Invalid PCM frame size")
    return {"realtimeInput": {"audio": {"mimeType": "audio/pcm;rate=16000",
                                        "data": base64.b64encode(chunk).decode("ascii")}}}

def read_wav(path):
    with wave.open(str(path), "rb") as f:
        if (f.getframerate(), f.getsampwidth(), f.getnchannels(), f.getcomptype()) != (RATE_IN, 2, 1, "NONE"):
            raise ProbeError("WAV must be 16000 Hz, PCM16, mono. Convert a consented recording first.")
        n = f.getnframes()
        if not 0 < n <= MAX_SECONDS * RATE_IN:
            raise ProbeError("Choose a nonempty recording at most 20 seconds.")
        data = f.readframes(n)
        if len(data) != n * 2 or rms(data) == 0:
            raise ProbeError("Invalid or entirely silent input.")
        return data

def rms(data):
    if not data:
        return 0
    return round(math.sqrt(sum(x[0]*x[0] for x in struct.iter_unpack("<h", data)) / (len(data)//2)), 2)

def parse_audio(message):
    content = message.get("serverContent", {})
    pcm = []
    for p in content.get("modelTurn", {}).get("parts", []):
        d = p.get("inlineData")
        if not d:
            continue
        mime = d.get("mimeType","")
        fields = mime.lower().split(";")
        if fields[0].strip() != "audio/pcm":
            raise ProbeError("Unexpected server audio MIME type")
        rates = [s.split("=",1)[1].strip() for s in fields[1:] if s.strip().startswith("rate=")]
        if rates and rates != [str(RATE_OUT)]:
            raise ProbeError("Unexpected server PCM rate")
        raw = base64.b64decode(d.get("data",""), validate=True)
        if len(raw)%2:
            raise ProbeError("Odd PCM frame length")
        pcm.append(raw)
    return pcm, content

def stereo(left, right):
    if len(left)%2 or len(right)%2:
        raise ProbeError("Invalid channel lengths")
    frames = max(len(left),len(right))//2
    out = bytearray(frames*4)
    for i in range(frames):
        j=i*2
        out[i*4:i*4+2] = left[j:j+2] or b"\0\0"
        out[i*4+2:i*4+4] = right[j:j+2] or b"\0\0"
    return bytes(out)

def wave_out(path, data, channels=1):
    # Do not overwrite prior tests silently.
    with open(path, "xb") as file:
        with wave.open(file, "wb") as f:
            f.setnchannels(channels)
            f.setsampwidth(2)
            f.setframerate(RATE_OUT)
            f.writeframes(data)

def timestamp(dt):
    return dt.isoformat(timespec="seconds").replace("+00:00","Z")

def mint(key, config):
    now = datetime.datetime.now(datetime.timezone.utc)
    body = {"uses": 1, "expireTime": timestamp(now + datetime.timedelta(minutes=10)),
            "newSessionExpireTime": timestamp(now + datetime.timedelta(minutes=1)),
            "bidiGenerateContentSetup": config}
    req = urllib.request.Request(f"https://{HOST}/v1beta/auth_tokens",
        data=json.dumps(body).encode(), headers={"x-goog-api-key":key,"Content-Type":"application/json"},
        method="POST")
    # No redirect or ambient HTTP proxy for credentials.
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    try:
        with opener.open(req, timeout=15) as response:
            result = json.loads(response.read(65536))
    except urllib.error.HTTPError as exc:
        raise ProbeError(f"Token mint HTTP {exc.code}") from None
    except Exception:
        raise ProbeError("Token mint failed (network/TLS/response)") from None
    token = result.get("name")
    if not isinstance(token, str) or not token:
        raise ProbeError("Token response lacks name")
    return token

async def recv(ws, state):
    async for message in ws:
        msg = json.loads(message)
        if "error" in msg:
            code = msg["error"].get("code")
            raise ProbeError(f"Server error code {code}" if isinstance(code,int) else "Server error")
        if "goAway" in msg:
            state["goaway"] = True
            raise ProbeError("Server GoAway during short probe")
        chunks, c = parse_audio(msg)
        for chunk in chunks:
            if len(state["pcm"]) + len(chunk) > RATE_OUT*2*60:
                raise ProbeError("Probe output exceeds 60 second limit")
            state["pcm"].extend(chunk)
        for name in ("inputTranscription","outputTranscription"):
            t = c.get(name,{}).get("text")
            if t:
                state[name] = state.get(name,0)+len(t)
        if c.get("turnComplete"):
            state["turns"] += 1

async def session(key, lang, pcm, auth, gate, ready):
    from websockets.asyncio.client import connect
    from websockets.exceptions import InvalidStatus, ConnectionClosed
    class NoRedirectConnect(connect):
        def process_redirect(self, exc):
            return exc
    config = setup(lang)
    state = {"pcm": bytearray(), "turns":0, "goaway":False, "sent_bytes":0, "setup":False}
    if auth == "token":
        token = await asyncio.to_thread(mint,key,config)
        uri = BASE+"BidiGenerateContentConstrained"
        headers={"Authorization":"Token "+token}
    else:
        uri=BASE+"BidiGenerateContent?"+urllib.parse.urlencode({"key":key})
        headers=None
    try:
        async with NoRedirectConnect(uri, additional_headers=headers, proxy=None, compression=None,
                           open_timeout=15, close_timeout=4, max_size=2**20,
                           ssl=ssl.create_default_context()) as ws:
            await ws.send(json.dumps({"setup":config}))
            first = json.loads(await asyncio.wait_for(ws.recv(),15))
            if "setupComplete" not in first:
                raise ProbeError("Setup not accepted")
            state["setup"]=True
            ready.set()
            await asyncio.wait_for(gate.wait(),30)
            receiver=asyncio.create_task(recv(ws,state))
            try:
                for i in range(0,len(pcm),CHUNK):
                    if receiver.done():
                        receiver.result()
                        raise ProbeError("Server closed before input ended")
                    chunk=pcm[i:i+CHUNK]
                    await ws.send(json.dumps(audio_message(chunk)))
                    state["sent_bytes"]+=len(chunk)
                    await asyncio.sleep(len(chunk)/(RATE_IN*2))
                await ws.send(json.dumps({"realtimeInput":{"audioStreamEnd":True}}))
                # Official sample allows final output to arrive. Keep receiving
                # after turnComplete; locally bound the final drain.
                done,_ = await asyncio.wait({receiver},timeout=8)
                if done:
                    receiver.result()
            finally:
                receiver.cancel()
                await asyncio.gather(receiver, return_exceptions=True)
    except InvalidStatus as exc:
        raise ProbeError(f"WebSocket HTTP {exc.response.status_code}") from None
    except ConnectionClosed as exc:
        code=exc.rcvd.code if exc.rcvd else 1006
        raise ProbeError(f"WebSocket closed ({code})") from None
    except (TimeoutError, OSError):
        raise ProbeError("Network or setup timeout") from None
    return state

async def run(key, langs, pcm, auth):
    gate=asyncio.Event()
    events=[asyncio.Event() for _ in langs]
    jobs=[asyncio.create_task(session(key,l,pcm,auth,gate,e)) for l,e in zip(langs,events)]
    barrier=asyncio.gather(*(e.wait() for e in events))
    try:
        async with asyncio.timeout(45):
            while not barrier.done():
                for task in jobs:
                    if task.done():
                        task.result()
                        raise ProbeError("Session ended before both were ready")
                await asyncio.sleep(.02)
            await barrier
        gate.set()
        return await asyncio.gather(*jobs)
    finally:
        barrier.cancel()
        for j in jobs:
            if not j.done(): j.cancel()
        await asyncio.gather(*jobs,barrier,return_exceptions=True)

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("wav", type=Path, help="Consented, <=20s PCM16 mono 16000 Hz WAV")
    p.add_argument("--target", choices=LANGUAGES, default="zh-Hans")
    p.add_argument("--right", choices=LANGUAGES, help="Optional second target; parallel sessions")
    p.add_argument("--auth", choices=("token","key"), default="token")
    p.add_argument("--out", type=Path, default=Path("probe-output"))
    args=p.parse_args()
    try:
        if args.target==args.right: raise ProbeError("Choose distinct target languages")
        pcm=read_wav(args.wav)
        if not sys.stdin.isatty():
            raise ProbeError("Use an interactive terminal; do not pass a key in arguments.")
        print("Audio goes directly to Google. Free-tier data may be used for product improvement. Your project may incur charges; confirm quota/billing first.")
        if args.auth=="key": print("Direct key mode uses a TLS WebSocket URL; no URL is printed. Prefer token mode.")
        if input("Send this consented recording? Type YES: ").strip()!="YES":
            print("Cancelled."); return 2
        key=getpass.getpass("AI Studio API key (not saved or shown): ").strip()
        if not key: raise ProbeError("Missing key")
        # Reserve new directory before any network call.
        args.out.mkdir(parents=True,exist_ok=False)
        langs=[args.target]+([args.right] if args.right else [])
        results=asyncio.run(run(key,langs,pcm,args.auth))
        report={"model":MODEL,"auth":args.auth,"input_bytes":len(pcm),"input_rms":rms(pcm),
                "note":"Nonzero audio is transport evidence only; manually listen and check translation and silence routing.",
                "sessions":[]}
        for l, st in zip(langs,results):
            blob=bytes(st["pcm"])
            if blob: wave_out(args.out/f"{l}.wav",blob)
            report["sessions"].append({"target":l,"setup_complete":st["setup"],"sent_bytes":st["sent_bytes"],
                "output_bytes":len(blob),"output_rms":rms(blob),"input_transcript_chars":st.get("inputTranscription",0),
                "output_transcript_chars":st.get("outputTranscription",0)})
        if len(results)==2 and any(s["pcm"] for s in results):
            wave_out(args.out/"left-right-diagnostic.wav",stereo(*[bytes(s["pcm"]) for s in results]),2)
        (args.out/"probe_result.json").write_text(json.dumps(report,indent=2),encoding="utf-8")
        print(json.dumps(report, indent=2))
        if not any(s["output_rms"]>0 for s in report["sessions"]):
            print("No audible translation received; not a successful audio test."); return 3
        print("Audio returned; open WAV locally and confirm meaning. Stereo file checks channel separation only, not live timing or physical earbuds.")
        return 0
    except ProbeError as exc:
        print("Probe failed:",str(exc),file=sys.stderr); return 1
    except KeyboardInterrupt:
        print("Stopped.",file=sys.stderr); return 130
    except Exception as exc:
        # Do not print arbitrary exceptions; URLs, credentials and audio may appear.
        print("Probe failed:",type(exc).__name__,file=sys.stderr); return 1

if __name__=="__main__": sys.exit(main())
