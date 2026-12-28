package com.yanbinzou.livetranslator

import org.junit.Test
import org.junit.Assert.*
import org.json.JSONObject
import java.nio.ByteBuffer
import java.nio.ByteOrder

class AudioCoreTest{
    private fun bytes(vararg samples:Int):ByteArray=ByteBuffer.allocate(samples.size*2).order(ByteOrder.LITTLE_ENDIAN).apply{samples.forEach{putShort(it.toShort())}}.array()
    @Test fun stereoIsolationAndSwap(){
        val m=StereoMixer();m.a.push(bytes(32767,-32768,100));m.b.push(bytes(1000,-1000))
        assertArrayEquals(shortArrayOf(32767,1000,-32768,-1000,100,0),m.render(3))
        m.swapped=true;m.a.push(bytes(1));m.b.push(bytes(2));assertArrayEquals(shortArrayOf(2,1),m.render(1))
        m.a.push(bytes(100));m.clear();assertArrayEquals(shortArrayOf(0,0),m.render(1))
    }
    @Test fun speakerRendersBothDirectionsAndOwnSpeechAlone(){
        val m=StereoMixer();m.publicMix=true
        m.b.push(bytes(1234,-1234));assertArrayEquals(shortArrayOf(1234,1234,-1234,-1234),m.render(2))
        m.a.push(bytes(20000));m.b.push(bytes(20000));assertArrayEquals(shortArrayOf(32767,32767),m.render(1))
    }
    @Test fun alternateOnlyConsumesSelectedChannel(){
        val m=StereoMixer();m.selectedChannel=1
        m.a.push(bytes(1000));m.b.push(bytes(2000))
        assertArrayEquals(shortArrayOf(2000,2000),m.render(1));assertEquals(1,m.a.queued())
        assertEquals(1,AlternateSpeaker.next(1,1,0,true))
        assertEquals(0,AlternateSpeaker.next(1,1,0,false))
        m.selectedChannel=0;assertArrayEquals(shortArrayOf(1000,1000),m.render(1))
        assertEquals(1,AlternateSpeaker.next(0,0,1,false))
        assertEquals(0,AlternateSpeaker.next(0,0,1,true))
    }
    @Test fun ringDropsOldestSamples(){
        val ring=PcmRing(3);ring.push(bytes(1,2,3,4,5));assertArrayEquals(shortArrayOf(3,4,5,0),ring.pull(4));assertEquals(2L,ring.dropped)
    }
    @Test fun translationSilenceCannotKeepSpeakerQueueAliveOrDiscardAudibleSamples(){
        val ring=PcmRing()
        val voice=bytes(*IntArray(480){if(it%2==0)800 else -800})
        val quiet=ByteArray(24000*2*4)
        assertEquals(0L,ring.pushTranslation(quiet))
        assertEquals(0,ring.queued())
        assertEquals(480L,ring.pushTranslation(voice))
        assertEquals(0L,ring.pushTranslation(quiet))
        assertEquals(5280,ring.queued())
        assertArrayEquals(ShortArray(480){if(it%2==0)800.toShort() else (-800).toShort()},ring.pull(480))
        assertTrue(ring.pull(4800).all{it==0.toShort()})
        assertEquals(0,ring.queued())
        assertEquals(0L,ring.dropped)
        assertTrue(ring.suppressedSilence>0)
        // A new utterance after prolonged silence is immediately queued intact.
        assertEquals(480L,ring.pushTranslation(voice))
        assertEquals(480,ring.queued())
        ring.clear()
        assertEquals(0L,ring.pushTranslation(ByteArray(960)))
        assertEquals(0,ring.queued())
    }
    @Test fun irregularCaptureFramingAndRateConversion(){
        val frames=mutableListOf<ByteArray>()
        val framer=InputFramer(16000){frames.add(it)}
        val src=ByteArray(6416){(it%256).toByte()}
        framer.push(src.copyOfRange(0,1000));framer.push(src.copyOfRange(1000,3200))
        framer.push(src.copyOfRange(3200,6416))
        assertEquals(2,frames.size);assertEquals(16,framer.retainedBytes)
        assertArrayEquals(src.copyOfRange(0,3200),frames[0])
        assertArrayEquals(src.copyOfRange(3200,6400),frames[1])
        for(sr in listOf(44100,48000)){
            val output=mutableListOf<ByteArray>();val f=InputFramer(sr){output.add(it)}
            val data=ByteArray(sr/10*2){if(it%2==0)100 else 0}
            f.push(data.copyOfRange(0,133));f.push(data.copyOfRange(133,data.size))
            assertEquals(1,output.size);assertEquals(0,f.retainedBytes)
            assertArrayEquals(ByteArray(3200){if(it%2==0)100 else 0},output.first())
        }
    }
    @Test fun localDownmixAndTailPadding(){
        val input=ByteBuffer.wrap(bytes(300,-100,-32000,30000))
        assertArrayEquals(bytes(100,-1000),downmixPcm16(input,2))
        val frames=mutableListOf<ByteArray>()
        val framer=InputFramer(16000){frames.add(it)}
        framer.push(bytes(5,-1));framer.flush()
        assertEquals(1,frames.size);assertEquals(3200,frames[0].size)
        assertArrayEquals(bytes(5,-1),frames[0].copyOfRange(0,4))
        assertTrue(frames[0].copyOfRange(4,3200).all{it==0.toByte()})
    }
    @Test fun allDocumentedLanguagesAndDirection(){
        assertEquals(78,Languages.codes.size)
        assertEquals(78,Languages.codes.toSet().size)
        assertEquals("en",Languages.codes[Languages.index("en",0)])
        assertEquals(0,Languages.index("invalid",0))
        Languages.codes.forEach { code ->
            assertEquals(code,LiveProtocol.setup(code).getJSONObject("generationConfig").getJSONObject("translationConfig").getString("targetLanguageCode"))
        }
        assertEquals(listOf(0 to "zh-Hans",1 to "ja"),Languages.channels(false,0,"zh-Hans","ja"))
        assertEquals(listOf(1 to "ja"),Languages.channels(false,2,"zh-Hans","ja"))
        assertEquals(listOf(0 to "zh-Hans"),Languages.channels(true,2,"zh-Hans","ja"))
    }
    @Test fun setupAndFraming(){
        val s=LiveProtocol.setup("zh-Hans")
        assertEquals("models/gemini-4-live-translate",s.getString("model"))
        val g=s.getJSONObject("generationConfig")
        assertEquals("AUDIO",g.getJSONArray("responseModalities").getString(0))
        assertFalse(g.getJSONObject("translationConfig").getBoolean("echoTargetLanguage"))
        assertEquals("zh-Hans",g.getJSONObject("translationConfig").getString("targetLanguageCode"))
        val f=ByteArray(3200){(it%256).toByte()}
        val msg=JSONObject(LiveProtocol.audio(f)).getJSONObject("realtimeInput").getJSONObject("audio")
        assertArrayEquals(f,java.util.Base64.getDecoder().decode(msg.getString("data")))
        assertArrayEquals(bytes(123,-234),LiveProtocol.pcm("audio/pcm;rate=24000",java.util.Base64.getEncoder().encodeToString(bytes(123,-234))))
    }
}
