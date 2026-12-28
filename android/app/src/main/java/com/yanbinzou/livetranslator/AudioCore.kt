package com.yanbinzou.livetranslator

/** Bounded ring drops oldest samples to preserve latency; all access synchronized. */
class PcmRing(private val capacity: Int = 24000 * 2) {
    private val data = ShortArray(capacity)
    private var read = 0
    private var count = 0
    var dropped: Long = 0; private set
    @Synchronized fun push(bytes: ByteArray) {
        require(bytes.size % 2 == 0)
        var i = 0
        while (i < bytes.size) {
            if (count == capacity) { read = (read+1)%capacity; count--; dropped++ }
            data[(read+count)%capacity] = ((bytes[i].toInt() and 255) or (bytes[i+1].toInt() shl 8)).toShort()
            count++; i+=2
        }
    }
    @Synchronized fun pull(n: Int): ShortArray {
        val out=ShortArray(n)
        repeat(minOf(n,count)) { i -> out[i]=data[read]; read=(read+1)%capacity; count-- }
        return out
    }
    @Synchronized fun clear() { read=0;count=0 }
    @Synchronized fun queued():Int=count
}
class StereoMixer {
    val a=PcmRing(); val b=PcmRing()
    @Volatile var swapped=false
    @Volatile var gainA=1f
    @Volatile var gainB=1f
    @Volatile var single=false
    @Volatile var publicMix=false
    @Volatile var selectedChannel:Int?=null
    fun clear(){a.clear();b.clear()}
    fun render(n:Int):ShortArray {
        val selected=selectedChannel
        val aa=if(selected==1)ShortArray(n)else a.pull(n)
        val bb=if(selected==0)ShortArray(n)else b.pull(n)
        val out=ShortArray(n*2)
        repeat(n){i->
            val x=scale(aa[i],gainA); val y=scale(bb[i],gainB)
            val mono=when { selected==0->x;selected==1->y;publicMix->(x.toInt()+y.toInt()).coerceIn(-32768,32767).toShort();else->x }
            out[i*2]=if(single||publicMix||selected!=null)mono else if(swapped)y else x
            out[i*2+1]=if(single||publicMix||selected!=null)mono else if(swapped)x else y
        }
        return out
    }
    private fun scale(x:Short,g:Float)=(x*g.coerceIn(0f,1f)).toInt().coerceIn(-32768,32767).toShort()
}
/** No private PCM is consumed during public playback or unverified route changes. */
object AlternateSpeaker {
    fun next(channel:Int,privateQueued:Int,publicQueued:Int,recentlyAudible:Boolean):Int {
        if(recentlyAudible)return channel
        return if(channel==0){if(privateQueued==0&&publicQueued>0)1 else 0}else if(publicQueued==0)0 else 1
    }
}
object LiveProtocol {
    const val MODEL = "models/gemini-4-live-translate"
    val languages = Languages.codes.toSet()
    fun setup(lang:String): org.json.JSONObject {
        require(lang in languages)
        return org.json.JSONObject().put("model",MODEL)
            .put("inputAudioTranscription",org.json.JSONObject())
            .put("outputAudioTranscription",org.json.JSONObject())
            .put("generationConfig",org.json.JSONObject().put("responseModalities",org.json.JSONArray().put("AUDIO"))
                .put("translationConfig",org.json.JSONObject().put("targetLanguageCode",lang).put("echoTargetLanguage",false)))
    }
    fun audio(data:ByteArray):String {
        require(data.size==3200)
        return org.json.JSONObject().put("realtimeInput",org.json.JSONObject().put("audio",
            org.json.JSONObject().put("mimeType","audio/pcm;rate=16000").put("data",java.util.Base64.getEncoder().encodeToString(data)))).toString()
    }
    fun pcm(mime:String,data:String):ByteArray {
        require(mime.substringBefore(";").trim().equals("audio/pcm",ignoreCase=true))
        val rate=mime.split(";").drop(1).firstOrNull{it.trim().startsWith("rate=")}?.substringAfter("=")?.trim()
        require(rate==null||rate=="24000")
        val raw=java.util.Base64.getDecoder().decode(data);require(raw.size%2==0 && raw.size<=24000*2*20)
        return raw
    }
}

/** Continuous PCM16LE mono downsampling + exact 100ms frames. Box filter
 * preserves stream duration at 44.1k/48k, unlike per-chunk resampling. */
class InputFramer(private val inputRate:Int, private val emit:(ByteArray)->Unit) {
    init { require(inputRate in 16000..192000) }
    private var low=-1
    private var phase=0
    private var sum=0L
    private var count=0
    private var frame=ByteArray(3200)
    private var pos=0
    val retainedBytes:Int get()=pos
    fun flush(){if(pos>0){val out=frame;frame=ByteArray(3200);pos=0;emit(out)}}
    fun push(bytes:ByteArray,size:Int=bytes.size) {
        require(size in 0..bytes.size)
        for(i in 0 until size) {
            val b=bytes[i].toInt() and 255
            if(low<0) { low=b; continue }
            val sample=(low or (b shl 8)).toShort().toInt();low=-1
            sum+=sample;count++;phase+=16000
            if(phase>=inputRate){
                phase-=inputRate
                val y=(sum/count).toInt()
                sum=0;count=0
                frame[pos++]=(y and 255).toByte();frame[pos++]=(y shr 8).toByte()
                if(pos==frame.size){val out=frame;frame=ByteArray(3200);pos=0;emit(out)}
            }
        }
    }
}
