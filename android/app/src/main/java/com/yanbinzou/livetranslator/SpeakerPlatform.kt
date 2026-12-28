package com.yanbinzou.livetranslator

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack

/** Shared production and Android instrumentation output construction. */
object SpeakerPlatform {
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
