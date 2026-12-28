package com.yanbinzou.livetranslator

import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.AudioTrack
import android.os.SystemClock
import android.os.Bundle
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs

/** Explicit opt-in real Gemini test. The credential and speech fixtures are
 * provisioned only to this disposable emulator's app-private directory. */
@RunWith(AndroidJUnit4::class)
class LiveTranslationDeviceTest {
    @Test fun actualGoogleBothDirectionsAndSpeakerPlayback(){
        val ctx=InstrumentationRegistry.getInstrumentation().targetContext
        val keyFile=File(ctx.filesDir,"live-test-key")
        assertTrue("Live test requires a temporary free-tier credential",keyFile.isFile)
        val key=keyFile.readText().trim()
        require(key.isNotEmpty())
        for((file,target) in listOf("english.pcm" to "zh-Hans","chinese.pcm" to "en")){
            val input=File(ctx.filesDir,file).readBytes()
            require(input.size%2==0&&input.size>=32000){"Speech fixture PCM must be valid"}
            val inputPeak=(input.indices step 2).maxOf{i->abs(((input[i].toInt() and 255) or (input[i+1].toInt() shl 8)).toShort().toInt())}
            assertTrue("Speech fixture must not be silent: $file peak=$inputPeak",inputPeak>1000)
            InstrumentationRegistry.getInstrumentation().sendStatus(0,Bundle().apply {
                putString("stream","LIVE_FIXTURE target=$target name=$file inputBytes=${input.size} peak=$inputPeak")
            })
            val ready=CountDownLatch(1);val audible=CountDownLatch(1)
            val failure=AtomicReference<String?>(null)
            val returned=AtomicLong(0);val nonzero=AtomicLong(0)
            val m=StereoMixer();m.publicMix=true
            val queue=if(target=="en")m.b else m.a
            val rendered=AtomicLong(0)
            val lastAudibleFrame=AtomicLong(-1)
            val lastPacket=AtomicLong(0)
            val lastMeaningful=AtomicLong(0)
            val sourceAudible=AtomicLong(0)
            val renderedAudible=AtomicLong(0)
            val outputText=StringBuffer()
            val inputText=StringBuffer()
            val writtenFrames=AtomicLong(0)
            val renderFailure=AtomicReference<String?>(null)
            val playing=AtomicBoolean(true)
            val track=SpeakerPlatform.createTrack()
            val manager=ctx.getSystemService(AudioManager::class.java)
            val speaker=manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
                .first{it.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}
            val readyRoute=CountDownLatch(1)
            assertTrue("Speaker route preference accepted",track.setPreferredDevice(speaker))
            track.play()
            val player=Thread {
                try {
                    while(playing.get()) {
                        val routeOK=track.routedDevice?.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                        if(routeOK)readyRoute.countDown()
                        val out=if(routeOK)m.render(480)else ShortArray(960)
                        val nonSilent=out.any{abs(it.toInt())>32}
                        if(!SpeakerPlatform.writeBlock(track,out,{playing.get()},{track.routedDevice?.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}))break
                        val end=writtenFrames.addAndGet((out.size/2).toLong())
                        if(nonSilent){
                            lastAudibleFrame.set(end);rendered.incrementAndGet()
                            renderedAudible.addAndGet((out.indices step 2).count{abs(out[it].toInt())>32}.toLong())
                        }
                    }
                }catch(t:Throwable){renderFailure.set("${t.javaClass.simpleName}: ${t.message}")}
            }.apply{start()}

            val socket=LiveSocket(key,target,true,object:LiveSocket.Listener{
                override fun ready(){ready.countDown()}
                override fun pcm(bytes:ByteArray){
                    returned.addAndGet(bytes.size.toLong())
                    val n=queue.pushTranslation(bytes)
                    lastPacket.set(SystemClock.elapsedRealtime())
                    if(n>0){
                        sourceAudible.addAndGet(n)
                        lastMeaningful.set(SystemClock.elapsedRealtime())
                        nonzero.incrementAndGet();audible.countDown()
                    }
                }
                override fun text(input:String?,output:String?,finished:Boolean){
                    if(!input.isNullOrBlank())inputText.append(input)
                    if(!output.isNullOrBlank()){outputText.append(output);lastMeaningful.set(SystemClock.elapsedRealtime())}
                }
                override fun failed(message:String,retry:Boolean){failure.set(message);ready.countDown();audible.countDown()}
            })
            try {
                assertTrue("Android speaker route must become active",readyRoute.await(5,TimeUnit.SECONDS))
                val head=track.playbackHeadPosition
                socket.start()
                assertTrue("Gemini setup deadline",ready.await(25,TimeUnit.SECONDS))
                assertNull(failure.get());assertTrue(socket.isReady)
                for(off in input.indices step 3200){
                    val frame=ByteArray(3200);input.copyInto(frame,0,off,minOf(input.size,off+3200))
                    assertTrue("Real PCM upload must succeed",socket.send(frame));SystemClock.sleep(100)
                }
                // Dialogue streams keep sending microphone frames even after the
                // speaker stops. Mirror that here, rather than signaling EOF
                // immediately after a possibly still-unrecognized last word.
                repeat(30){
                    assertTrue("Real silence upload must succeed",socket.send(ByteArray(3200)))
                    SystemClock.sleep(100)
                }
                assertTrue("Gemini must return nonzero translated PCM",audible.await(35,TimeUnit.SECONDS))
                assertNull(failure.get());assertTrue(returned.get()>0&&nonzero.get()>0)
                // Require final queued audio to drain, not merely the first nonzero frame.
                // Continuous translation might not emit turnComplete; use a quiet-window
                // after end-of-input plus the actual decoded output transcript.
                val deadline=SystemClock.elapsedRealtime()+45000
                fun outputContainsExpectedConcept():Boolean {
                    val t=outputText.toString().lowercase()
                    return if(target=="en")
                        (t.contains("canal")||t.contains("channel")||t.contains("waterway")) &&
                        (t.contains("qin")||t.contains("chin dynasty")||t.contains("lingqu")||t.contains("ling qu")||t.contains("ling canal"))
                    else t.contains("车站")||t.contains("車站")
                }
                while(SystemClock.elapsedRealtime()<deadline && failure.get()==null && renderFailure.get()==null){
                    if(outputContainsExpectedConcept() && rendered.get()>=10 && queue.queued()==0 &&
                        sourceAudible.get()==renderedAudible.get() && lastMeaningful.get()>0 && SystemClock.elapsedRealtime()-lastMeaningful.get()>=5000)break
                    SystemClock.sleep(50)
                }
                InstrumentationRegistry.getInstrumentation().sendStatus(0,Bundle().apply {
                    putString("stream","LIVE_DRAIN target=$target received=${returned.get()} rendered=${rendered.get()} queued=${queue.queued()} dropped=${queue.dropped} packetAgeMs=${SystemClock.elapsedRealtime()-lastPacket.get()} meaningfulAgeMs=${SystemClock.elapsedRealtime()-lastMeaningful.get()} sourceAudible=${sourceAudible.get()} renderedAudible=${renderedAudible.get()} suppressedSilence=${queue.suppressedSilence} route=${track.routedDevice?.type} head=${track.playbackHeadPosition} totalWritten=${writtenFrames.get()} renderError=${renderFailure.get()} inputTranscript=${inputText.toString().take(300)} transcript=${outputText.toString().take(300)}")
                })
                assertNull("Cloud session failure",failure.get())
                assertNull("Audio renderer failure",renderFailure.get())
                assertTrue("Target transcript must include the expected translated concept for $target: ${outputText.toString().take(300)}",outputContainsExpectedConcept())
                assertTrue("At least 200ms of non-silent translated blocks must render for $target: ${rendered.get()}",rendered.get()>=10)
                assertTrue("Decoded translation PCM drained for $target: queued=${queue.queued()}, dropped=${queue.dropped}",queue.queued()==0 && queue.dropped==0L)
                assertTrue("No audible PCM sample lost for $target: source=${sourceAudible.get()} rendered=${renderedAudible.get()}",sourceAudible.get()>0 && sourceAudible.get()==renderedAudible.get())
                assertTrue("No more audible PCM or transcript after fixture",SystemClock.elapsedRealtime()-lastMeaningful.get()>=5000)
                val marker=lastAudibleFrame.get()
                val headDeadline=SystemClock.elapsedRealtime()+5000
                while(track.playbackHeadPosition.toLong()<marker && SystemClock.elapsedRealtime()<headDeadline)SystemClock.sleep(50)
                val after=track.playbackHeadPosition
                assertEquals("Speaker route after translation",AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,track.routedDevice?.type)
                assertTrue("Playback head must pass the actual audible block: before=$head, marker=$marker, after=$after",marker>0&&after.toLong()>=marker&&after>head)
                InstrumentationRegistry.getInstrumentation().sendStatus(0,Bundle().apply {
                    putString("stream","LIVE_TRANSLATION target=$target receivedBytes=${returned.get()} nonzeroChunks=${nonzero.get()} renderedBlocks=${rendered.get()} droppedSamples=${queue.dropped} playbackHead=$after audibleBlockEnd=$marker sourceAudible=${sourceAudible.get()} renderedAudible=${renderedAudible.get()} suppressedSilence=${queue.suppressedSilence} transcript=${outputText.toString().take(300)}")
                })
            }finally{
                socket.stop();playing.set(false);player.join(3000)
                track.stop();track.release()
            }
        }
    }
}
