import base64, struct, unittest, sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"probe"))
from live_probe import *

class ProtocolTests(unittest.TestCase):
    def test_setup(self):
        self.assertEqual(setup("zh-Hans")["generationConfig"]["translationConfig"],{"targetLanguageCode":"zh-Hans","echoTargetLanguage":False})
        self.assertEqual(setup("en")["model"], MODEL)
        self.assertRaises(ProbeError,setup,"zh")
    def test_chunk(self):
        pcm=bytes(CHUNK)
        self.assertEqual(base64.b64decode(audio_message(pcm)["realtimeInput"]["audio"]["data"]),pcm)
        for invalid in [b"",b"x",bytes(CHUNK+2)]:
            self.assertRaises(ProbeError,audio_message,invalid)
    def test_parse(self):
        pcm=struct.pack("<hh",123,-456)
        d={"inlineData":{"mimeType":"audio/pcm;rate=24000","data":base64.b64encode(pcm).decode()}}
        chunks,c=parse_audio({"serverContent":{"modelTurn":{"parts":[{"text":"not audio"},d,d]},"outputTranscription":{"text":"test"}}})
        self.assertEqual(chunks,[pcm,pcm])
        self.assertEqual(c["outputTranscription"]["text"],"test")
        d["inlineData"]["mimeType"]="audio/pcm;rate=16000"
        self.assertRaises(ProbeError,parse_audio,{"serverContent":{"modelTurn":{"parts":[d]}}})
    def test_stereo(self):
        l=struct.pack("<hh",1,-2);r=struct.pack("<h",3)
        self.assertEqual(struct.unpack("<hhhh",stereo(l,r)),(1,3,-2,0))
        self.assertEqual(struct.unpack("<hh",stereo(b"",r)),(0,3))
        self.assertEqual(struct.unpack("<hhhh",stereo(r,l)),(3,1,0,-2))
        self.assertRaises(ProbeError,stereo,b"x",r)
    def test_rms(self):
        self.assertEqual(rms(b""),0)
        self.assertEqual(rms(struct.pack("<hh",123,-123)),123)

if __name__=="__main__": unittest.main()
