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
                    assertTrue(track.write(silence,0,silence.size,AudioTrack.WRITE_BLOCKING)>0)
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
                    assertEquals(out.size,track.write(out,0,out.size,AudioTrack.WRITE_BLOCKING))
                }
                assertTrue("AudioTrack playback head must advance",track.playbackHeadPosition>head)
            }
        } finally { track.stop();track.release() }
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
