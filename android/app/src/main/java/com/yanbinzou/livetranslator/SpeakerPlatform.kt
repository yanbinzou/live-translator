package com.yanbinzou.livetranslator

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.SystemClock

/** Shared production and Android instrumentation output construction. */
object SpeakerPlatform {
    /** Avoid a permanently blocked AudioTrack write. Partial blocks are completed in
     * order; a stalled playing stream is paused/resumed once without flushing PCM.
     * A route change never authorizes writing a non-silent block to another device. */
    fun writeBlock(track:AudioTrack, samples:ShortArray,
                   running:()->Boolean={true}, allowedRoute:()->Boolean={true}):Boolean {
        var offset=0
        var lastProgress=SystemClock.elapsedRealtime()
        var recovered=false
        val audible=samples.any{it!=0.toShort()}
        while(offset<samples.size){
            if(!running())return false
            if(audible&&!allowedRoute())error("audio route changed during output")
            val n=track.write(samples,offset,samples.size-offset,AudioTrack.WRITE_NON_BLOCKING)
            if(n<0)error("AudioTrack write failed code=$n")
            if(n>0){
                offset+=n
                lastProgress=SystemClock.elapsedRealtime()
                continue
            }
            val stall=SystemClock.elapsedRealtime()-lastProgress
            if(stall>=1500&&!recovered){
                if(!running())return false
                if(audible&&!allowedRoute())error("audio route changed before recovery")
                recovered=true
                track.pause()
                if(!running())return false
                track.play()
            }else if(stall>=3500)error("AudioTrack stalled; head=${track.playbackHeadPosition}, state=${track.playState}, written=$offset")
            Thread.sleep(5)
        }
        return true
    }

    fun createTrack():AudioTrack {
        val attr=AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build()
        val min=AudioTrack.getMinBufferSize(24000,AudioFormat.CHANNEL_OUT_STEREO,AudioFormat.ENCODING_PCM_16BIT)
        require(min>0)
        val track=AudioTrack.Builder().setAudioAttributes(attr)
            .setAudioFormat(AudioFormat.Builder().setSampleRate(24000).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
            .setBufferSizeInBytes(maxOf(min,9600)).setTransferMode(AudioTrack.MODE_STREAM).build()
        if(track.state!=AudioTrack.STATE_INITIALIZED){track.release();error("AudioTrack initialization failed")}
        return track
    }
}
