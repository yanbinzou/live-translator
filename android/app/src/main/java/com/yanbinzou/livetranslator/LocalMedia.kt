package com.yanbinzou.livetranslator

import android.content.Context
import android.media.*
import android.net.Uri
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Reads only the user's selected document, using public codecs and no MediaCrypto.
 * PCM is taken from decoded audio before MediaPlayer gain is applied.
 * The worker is cancellable and uses the original player's time rather than
 * flooding the server with a decoded file. Old workers have their own generation.
 */
class LocalMediaDecoder(
    private val context:Context,
    private val uri:Uri,
    private val startMs:Int,
    private val clockMs:()->Int,
    private val send:(ByteArray)->Unit,
    private val finished:()->Unit,
    private val failed:()->Unit
){
    private val stopped=AtomicBoolean(false)
    @Volatile private var thread:Thread?=null
    fun start(){ thread=Thread({decode()},"local-media-pcm").apply{start()} }
    fun stop(){stopped.set(true);thread?.interrupt()}
    private fun decode(){
        var extractor:MediaExtractor?=null
        var decoder:MediaCodec?=null
        try{
            val x=MediaExtractor();extractor=x;x.setDataSource(context,uri,null)
            // Reject declared DRM metadata, encrypted samples and protected codecs.
            require(x.drmInitData==null)
            val index=(0 until x.trackCount).firstOrNull {
                x.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/")==true
            }?:error("no audio")
            val format=x.getTrackFormat(index)
            val mime=requireNotNull(format.getString(MediaFormat.KEY_MIME))
            val rate=format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            require(rate in 16000..192000)
            x.selectTrack(index)
            if(startMs>0)x.seekTo(startMs*1000L,MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val c=MediaCodec.createDecoderByType(mime);decoder=c
            c.configure(format,null,null,0);c.start()
            var inputEnded=false;var outputEnded=false
            var sampleRate=0;var channels=0
            var frameStartUs=startMs*1000L
            var sampleCursor=0L
            var framer:InputFramer?=null
            val outputInfo=MediaCodec.BufferInfo()
            var inactivity=0
            while(!stopped.get()&&!outputEnded){
                var progressed=false
                if(!inputEnded){
                    val id=c.dequeueInputBuffer(10000)
                    if(id>=0){
                        progressed=true
                        val input=requireNotNull(c.getInputBuffer(id));input.clear()
                        val size=x.readSampleData(input,0)
                        if(size<0){
                            c.queueInputBuffer(id,0,0,0,MediaCodec.BUFFER_FLAG_END_OF_STREAM);inputEnded=true
                        }else{
                            require(x.sampleFlags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED==0)
                            require(x.sampleTime>=0)
                            c.queueInputBuffer(id,0,size,x.sampleTime,0);x.advance()
                        }
                    }
                }
                when(val id=c.dequeueOutputBuffer(outputInfo,10000)){
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        progressed=true
                        val f=c.outputFormat
                        sampleRate=f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels=f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        val enc=if(f.containsKey(MediaFormat.KEY_PCM_ENCODING))f.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
                        require(sampleRate in 16000..192000&&channels in 1..8&&enc==AudioFormat.ENCODING_PCM_16BIT)
                        // Output format changes mid-stream require a fresh resampler.
                        val rateNow=sampleRate
                        framer=InputFramer(rateNow){pcm ->
                            val deadline=frameStartUs/1000 + sampleCursor*100
                            while(!stopped.get()&&clockMs().toLong()+150<deadline)Thread.sleep(15)
                            if(!stopped.get())send(pcm)
                            sampleCursor++
                        }
                        sampleCursor=0
                    }
                    MediaCodec.INFO_TRY_AGAIN_LATER -> {}
                    else -> if(id>=0){
                        progressed=true
                        try{
                            if(outputInfo.size>0){
                                require(framer!=null&&channels>0)
                                val out=requireNotNull(c.getOutputBuffer(id)).duplicate().order(ByteOrder.LITTLE_ENDIAN)
                                out.position(outputInfo.offset);out.limit(outputInfo.offset+outputInfo.size)
                                val frameBytes=channels*2
                                require(outputInfo.size%frameBytes==0)
                                // Seek returns the earlier sync sample: drop PCM preceding chosen playback time.
                                val skipFrames=((startMs*1000L-outputInfo.presentationTimeUs).coerceAtLeast(0L)*sampleRate/1000000L)
                                    .coerceAtMost((outputInfo.size/frameBytes).toLong()).toInt()
                                out.position(out.position()+skipFrames*frameBytes)
                                val mono=downmixPcm16(out,channels)
                                if(sampleCursor==0L&&framer.retainedBytes==0)frameStartUs=maxOf(startMs*1000L,outputInfo.presentationTimeUs+skipFrames*1000000L/sampleRate)
                                framer.push(mono)
                            }
                        }finally{c.releaseOutputBuffer(id,false)}
                        if(outputInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM!=0)outputEnded=true
                    }
                }
                if(progressed)inactivity=0 else if(++inactivity>750)error("decoder timed out")
            }
            if(!stopped.get()){framer?.flush();finished()}
        }catch(_:Exception){if(!stopped.get())failed()}
        finally{try{decoder?.stop()}catch(_:Exception){};try{decoder?.release()}catch(_:Exception){};try{extractor?.release()}catch(_:Exception){}}
    }
}
/** Pure PCM16LE interleaved downmix, never modifies the original player's volume. */
fun downmixPcm16(input:ByteBuffer,channels:Int):ByteArray{
    require(channels in 1..8&&input.remaining()%(channels*2)==0)
    val frames=input.remaining()/(channels*2)
    val result=ByteArray(frames*2)
    val pcm=input.slice().order(ByteOrder.LITTLE_ENDIAN)
    repeat(frames){i->
        var sum=0
        repeat(channels){sum+=pcm.short.toInt()}
        val sample=sum/channels
        result[i*2]=sample.toByte();result[i*2+1]=(sample shr 8).toByte()
    }
    return result
}
