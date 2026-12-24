package com.yanbinzou.livetranslator

import okhttp3.*
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.RequestBody.Companion.toRequestBody
import okio.ByteString
import org.json.JSONObject
import java.net.Proxy
import java.time.Instant
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class LiveSocket(
    private val key:String,private val lang:String,private val direct:Boolean,
    private val listener:Listener
){
    interface Listener {
        fun ready()
        fun pcm(bytes:ByteArray)
        fun text(input:String?,output:String?,finished:Boolean)
        fun failed(message:String,retry:Boolean)
    }
    companion object {
        val client=OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
            .proxy(Proxy.NO_PROXY).connectTimeout(15,TimeUnit.SECONDS)
            .readTimeout(20,TimeUnit.SECONDS).pingInterval(20,TimeUnit.SECONDS).build()
        private const val host="generativelanguage.googleapis.com"
        fun httpError(code:Int):Pair<String,Boolean> = when(code) {
            400 -> "请求参数或模型不兼容（HTTP 400）" to false
            401,403 -> "Key 无效或模型无访问权限（HTTP $code）" to false
            404 -> "模型/接口不可用（HTTP 404）" to false
            429 -> "配额或速率超限（429），请稍后手动重试" to false
            else -> "连接失败（HTTP $code）" to (code>=500)
        }
    }
    @Volatile private var socket:WebSocket?=null
    @Volatile private var mintCall:Call?=null
    @Volatile var isReady=false; private set
    private val ended=AtomicBoolean(false)
    fun start() {
        val setup=LiveProtocol.setup(lang)
        val head = Request.Builder()
        if (direct) {
            val url=HttpUrl.Builder().scheme("https").host(host)
                .addPathSegments("ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")
                .addQueryParameter("key",key).build()
            head.url(url)
        } else {
            val now=Instant.now()
            val body=JSONObject().put("uses",1).put("expireTime",now.plusSeconds(600).toString())
                .put("newSessionExpireTime",now.plusSeconds(60).toString()).put("bidiGenerateContentSetup",setup)
            val req=Request.Builder().url("https://$host/v1beta/auth_tokens").header("x-goog-api-key",key)
                .post(body.toString().toRequestBody("application/json".toMediaType())).build()
            try {
                val call=client.newCall(req);mintCall=call
                if(ended.get()){call.cancel();return}
                call.execute().use{r->
                    if(!r.isSuccessful){val(m,retry)=httpError(r.code);report("短期令牌: $m",retry);return}
                    val name=JSONObject(r.body?.string()?: "").getString("name")
                    require(name.startsWith("authTokens/")||name.isNotBlank())
                    head.url("https://$host/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContentConstrained")
                        .header("Authorization","Token $name")
                }
            }catch(_:Exception){report("短期令牌请求失败（网络、TLS或响应格式）",true);return}
            finally{mintCall=null}
        }
        if(ended.get())return
        val ws=client.newWebSocket(head.build(),object:WebSocketListener(){
            override fun onOpen(webSocket:WebSocket,response:Response){
                if(ended.get()){webSocket.cancel();return}
                if(!webSocket.send(JSONObject().put("setup",setup).toString()))report("setup 发送失败",true)
            }
            override fun onMessage(webSocket:WebSocket,text:String)=decode(text)
            override fun onMessage(webSocket:WebSocket,bytes:ByteString)=decode(bytes.utf8())
            override fun onClosing(webSocket:WebSocket,code:Int,reason:String){
                webSocket.close(1000,null)
                val low=reason.lowercase()
                if(low.contains("quota")||low.contains("resource_exhausted")||low.contains("rate limit"))report("服务配额不足，请稍后手动重试",false)
                else if(low.contains("api key")||low.contains("unauthenticated")||low.contains("permission denied"))report("鉴权或模型权限失败",false)
                else if(code==1008)report("服务关闭（1008，可能空闲超时）",true)
                else report("连接关闭（$code）",true)
            }
            override fun onFailure(webSocket:WebSocket,t:Throwable,response:Response?){
                if(response!=null){val(m,r)=httpError(response.code);report(m,r)}
                else report("WebSocket 网络/TLS错误",true)
            }
        })
        socket=ws
        if(ended.get())ws.cancel()
    }
    private fun decode(raw:String){
        if(ended.get())return
        try{
            require(raw.length<2_000_000)
            val o=JSONObject(raw)
            if(o.has("error")){
                val err=o.optJSONObject("error")
                val code=when(err?.optString("status")){
                    "RESOURCE_EXHAUSTED"->429;"UNAUTHENTICATED"->401;"PERMISSION_DENIED"->403
                    else->err?.optInt("code")?:0
                }
                val (m,r)=httpError(code);report(m,r);return
            }
            if(o.has("goAway")){report("服务会话即将结束，正在轮换",true);return}
            if(o.has("setupComplete")){isReady=true;listener.ready()}
            val c=o.optJSONObject("serverContent")?:return
            val i=c.optJSONObject("inputTranscription")
            val t=c.optJSONObject("outputTranscription")
            listener.text(i?.optString("text")?.takeIf{it.isNotEmpty()},t?.optString("text")?.takeIf{it.isNotEmpty()},c.optBoolean("turnComplete"))
            val p=c.optJSONObject("modelTurn")?.optJSONArray("parts")
            if(p!=null)repeat(p.length()){n->
                val data=p.optJSONObject(n)?.optJSONObject("inlineData")
                if(data!=null)listener.pcm(LiveProtocol.pcm(data.optString("mimeType"),data.getString("data")))
            }
        }catch(_:Exception){report("服务返回音频/消息格式异常",false)}
    }
    fun send(pcm:ByteArray):Boolean{
        val ws=socket ?:return false
        if(!isReady||ended.get())return false
        if(ws.queueSize()>64000){report("上行积压，正在重连",true);return false}
        return ws.send(LiveProtocol.audio(pcm))
    }
    fun finishInput(){if(isReady&&!ended.get())socket?.send("{\"realtimeInput\":{\"audioStreamEnd\":true}}")}
    fun stop(){
        ended.set(true);isReady=false
        mintCall?.cancel();mintCall=null
        socket?.close(1000,"Stopped");socket?.cancel();socket=null
    }
    private fun report(m:String,r:Boolean){
        if(ended.compareAndSet(false,true)){isReady=false;socket?.cancel();listener.failed(m,r)}
    }
}
