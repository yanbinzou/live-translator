package com.yanbinzou.livetranslator

import android.app.Instrumentation
import android.content.Intent
import android.media.*
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.sin

@RunWith(AndroidJUnit4::class)
class SpeakerDeviceTest {
    private val inst:Instrumentation get()=InstrumentationRegistry.getInstrumentation()
    @Test fun realAndroidAudioTrackSpeakerBothDirections() {
        val manager=inst.targetContext.getSystemService(AudioManager::class.java)
        val speaker=manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .firstOrNull{it.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}
        assertNotNull("Android must expose its emulated speaker",speaker)
        val track=SpeakerPlatform.createTrack()
        try {
            assertTrue(track.setPreferredDevice(speaker))
            track.play()
            val silence=ShortArray(960)
            repeat(75) {
                if(track.routedDevice?.type!=AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
                    assertTrue(SpeakerPlatform.writeBlock(track,silence))
            }
            assertEquals(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,track.routedDevice?.type)
            val m=StereoMixer();m.publicMix=true
            for(ch in 0..1){
                val pcm=ByteBuffer.allocate(480*2).order(ByteOrder.LITTLE_ENDIAN)
                repeat(480){pcm.putShort((sin(2*Math.PI*(if(ch==0)440 else 660)*it/24000)*2000).toInt().toShort())}
                val head=track.playbackHeadPosition
                repeat(25){
                    (if(ch==0)m.a else m.b).push(pcm.array())
                    val out=m.render(480)
                    assertTrue(out.any{it!=0.toShort()})
                    assertEquals(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,track.routedDevice?.type)
                    assertTrue(SpeakerPlatform.writeBlock(track,out,allowedRoute={track.routedDevice?.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}))
                }
                assertTrue("AudioTrack playback head must advance",track.playbackHeadPosition>head)
            }
        } finally { track.stop();track.release() }
    }
    @Test fun sustainedSpeakerOutputDrainsBursts() {
        val manager=inst.targetContext.getSystemService(AudioManager::class.java)
        val speaker=manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            .first{it.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}
        val track=SpeakerPlatform.createTrack()
        val m=StereoMixer();m.publicMix=true
        val tone=ByteBuffer.allocate(12000*2).order(ByteOrder.LITTLE_ENDIAN)
        repeat(12000){tone.putShort((sin(2*Math.PI*440*it/24000)*2000).toInt().toShort())}
        try {
            assertTrue(track.setPreferredDevice(speaker));track.play()
            val start=SystemClock.elapsedRealtime()
            var written=0L;var lastAudible=0L;var burst=0
            while(SystemClock.elapsedRealtime()-start<35000){
                val elapsed=SystemClock.elapsedRealtime()-start
                if(burst<6 && elapsed>=1000+burst*5000){
                    (if(burst%2==0)m.a else m.b).push(tone.array());burst++
                }
                val ok=track.routedDevice?.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                val out=if(ok)m.render(480)else ShortArray(960)
                assertTrue(SpeakerPlatform.writeBlock(track,out,allowedRoute={track.routedDevice?.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}))
                written+=480
                if(out.any{it!=0.toShort()})lastAudible=written
            }
            assertEquals(6,burst);assertEquals(0,m.a.queued());assertEquals(0,m.b.queued())
            assertTrue("Playback head passed last audible burst: head=${track.playbackHeadPosition}, marker=$lastAudible",lastAudible>0&&track.playbackHeadPosition.toLong()>=lastAudible)
            assertEquals(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER,track.routedDevice?.type)
        }finally{track.stop();track.release()}
    }
    @Test fun realAndroidMicrophoneFrames() {
        val activity=inst.startActivitySync(Intent(inst.targetContext,MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        var record:AudioRecord?=null
        try {
            val rate=16000
            val min=AudioRecord.getMinBufferSize(rate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT)
            assertTrue(min>0)
            val r=AudioRecord.Builder().setAudioSource(MediaRecorder.AudioSource.MIC)
                .setAudioFormat(AudioFormat.Builder().setSampleRate(rate).setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build())
                .setBufferSizeInBytes(maxOf(min*2,6400)).build()
            record=r
            assertEquals(AudioRecord.STATE_INITIALIZED,r.state);r.startRecording()
            assertEquals(AudioRecord.RECORDSTATE_RECORDING,r.recordingState)
            var count=0
            val f=InputFramer(r.sampleRate){pcm->assertEquals(3200,pcm.size);count++}
            val buf=ByteArray(3200)
            repeat(10){val n=r.read(buf,0,buf.size,AudioRecord.READ_BLOCKING);assertTrue(n>0);f.push(buf,n)}
            assertTrue(count>0)
        } finally {try{record?.stop()}finally{record?.release();inst.runOnMainSync{activity.finish()}}}
    }
}
