package com.yanbinzou.livetranslator

import android.app.*
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.*
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.*
import android.net.Uri
import android.view.Surface
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

/** Service owns platform resources. UI observes in-memory status; text never written to disk. */
class TranslateService: Service() {
    companion object {
        @Volatile var status="空闲"; private set
        @Volatile var transcriptA=""; private set
        @Volatile var transcriptB=""; private set
        @Volatile var sourceText=""; private set
        @Volatile var running=false; private set
        @Volatile var paused=false; private set
        @Volatile var direction=0 // 0 auto, 1 target A, 2 target B
        @Volatile var swap=false
        @Volatile var volumeA=1f
        @Volatile var volumeB=1f
        @Volatile var inputPeak=0; private set
        @Volatile var receivedBytes=0L; private set
        @Volatile var droppedSamples=0L; private set
        @Volatile var captureWarning=""; private set
        @Volatile var canDuck=false; private set
        @Volatile var localSurface:Surface?=null
        @Volatile var localActive=false; private set
        @Volatile var localPositionMs=0; private set
        @Volatile var localDurationMs=0; private set
        @Volatile var originalGain=0.1f
        const val SEEK="seek";const val SURFACE="surface";const val GAIN="gain"
        const val START="start";const val STOP="stop";const val PAUSE="pause";const val RESUME="resume"
        const val DUCK="duck"
    }
    private val handler=Handler(Looper.getMainLooper())
    private val network=Executors.newFixedThreadPool(3)
    private val mixer=StereoMixer()
    private val live=AtomicBoolean(false)
    @Volatile private var generation=0
    private var attempts=0
    private var consecutiveReadySince=0L
    private var connectedAt=0L
    private var sockets=listOf<LiveSocket>()
    @Volatile private var currentSockets=listOf<LiveSocket>()
    @Volatile private var audio:AudioTrack?=null
    private var recorder:AudioRecord?=null
    private var projection:MediaProjection?=null
    private var projectionCallback:MediaProjection.Callback?=null
    private var captureThread:Thread?=null
    private var renderThread:Thread?=null
    private lateinit var audioManager:AudioManager
    private var focusRequest:AudioFocusRequest?=null
    private var originalMode=AudioManager.MODE_NORMAL
    private var modeChanged=false
    private var media=false
    private var speakerMode=0 // 0 stereo, 1 public both, 2 alternating
    @Volatile private var selectedChannel=0
    @Volatile private var routeDeadline=0L
    @Volatile private var lastPublicPCM=0L
    private fun speakerDevice()=audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstOrNull{it.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER}
    private fun headphoneDevice()=audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstOrNull{isHeadphone(it)}
    private fun wantedRoute():AudioDeviceInfo?=if(speakerMode==1||(speakerMode==2&&selectedChannel==1))speakerDevice()else headphoneDevice()
    private fun routeOK(t:AudioTrack):Boolean {
        if(media)return true
        val actual=t.routedDevice?:return false
        return if(speakerMode==1||(speakerMode==2&&selectedChannel==1))actual.type==AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
               else validRoute(actual)
    }
    private var local=false
    private var localUri:Uri?=null
    private var localPlayer:MediaPlayer?=null
    private var localDecoder:LocalMediaDecoder?=null
    private var localPrepared=false
    private var localSeeking=false
    private var localCompleted=false
    @Volatile private var decodeEpoch=0
    private var direct=false
    private var languageA="zh-Hans";private var languageB="en"
    private var key:String?=null
    @Volatile private var lastInput=0L
    private val routeListener=AudioRouting.OnRoutingChangedListener { updateRoute() }

    override fun onCreate(){
        super.onCreate()
        audioManager=getSystemService(AudioManager::class.java)
        getSystemService(NotificationManager::class.java).createNotificationChannel(NotificationChannel("translator","实时翻译",NotificationManager.IMPORTANCE_LOW))
    }
    override fun onBind(intent:Intent?)=null
    override fun onStartCommand(intent:Intent?,flags:Int,startId:Int):Int{
        when(intent?.action){
            START -> if(!live.get()) start(intent)
            STOP -> stopAll("已结束")
            PAUSE -> if(live.get()){paused=true;status="已暂停，采集和连接已释放";closeSessions();if(local)pauseLocal() else releaseRecorder();mixer.clear();audio?.pause();audio?.flush();releaseFocus()}
            RESUME -> if(live.get()&&paused){
                paused=false;attempts=0
                try{audio?.play();if(local){if(localPrepared&&!localSeeking&&!localCompleted)openSessions()}else{configureRecorder();openSessions()}}catch(_:Exception){stopAll("恢复采集失败，请重新授权")}
            }
            DUCK -> if(live.get()&&media&&!local){if(focusRequest==null)requestDuck()else releaseFocus()}
            SURFACE -> if(live.get()&&local)localPlayer?.setSurface(localSurface?.takeIf{it.isValid})
            GAIN -> if(live.get()&&local)try{localPlayer?.setVolume(originalGain,originalGain)}catch(_:Exception){}
            SEEK -> if(live.get()&&local)seekLocal(intent.getIntExtra("delta",0))
        }
        return START_NOT_STICKY
    }
    @Suppress("DEPRECATION")
    private fun start(intent:Intent){
        local=intent.getBooleanExtra("local",false)
        media=local||intent.getBooleanExtra("media",false)
        direct=intent.getBooleanExtra("direct",false)
        speakerMode=intent.getIntExtra("speakerMode",0).coerceIn(0,2);selectedChannel=0;lastPublicPCM=0L
        languageA=intent.getStringExtra("langA")?:"zh-Hans";languageB=intent.getStringExtra("langB")?:"en"
        try{
            startForeground(1,notice(),if(local)ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else if(media)ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION else ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            key=KeyStoreBox(this).load()
            require(!key.isNullOrBlank())
            require(languageA in LiveProtocol.languages && (media||languageB in LiveProtocol.languages&&languageA!=languageB))
            if(local){
                localUri=requireNotNull(intent.data);require(localUri?.scheme=="content")
            }else if(media){
                val projData = if(Build.VERSION.SDK_INT>=33)intent.getParcelableExtra("projectionData",Intent::class.java) else intent.getParcelableExtra<Intent>("projectionData")
                requireNotNull(projData)
                projection=getSystemService(MediaProjectionManager::class.java).getMediaProjection(intent.getIntExtra("resultCode",Activity.RESULT_CANCELED),projData)
                    ?:error("projection")
                projectionCallback=object:MediaProjection.Callback(){override fun onStop(){stopAll("系统已撤销屏幕音频捕获授权")}}
                projection!!.registerCallback(projectionCallback!!,handler)
            }else{
                val stereoOutputs=audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).filter{isHeadphone(it)}
                if(speakerMode!=1&&stereoOutputs.isEmpty()){stopAll("未发现可用耳机，请连接耳机或选择双方扬声器");return}
                if(speakerMode!=0&&speakerDevice()==null){stopAll("未发现手机扬声器");return}
                originalMode=audioManager.mode
                if(originalMode!=AudioManager.MODE_NORMAL){audioManager.mode=AudioManager.MODE_NORMAL;modeChanged=true}
            }
            sourceText="";transcriptA="";transcriptB="";captureWarning="";receivedBytes=0;inputPeak=0;droppedSamples=0
            attempts=0;paused=false;direction=if(speakerMode!=0)0 else intent.getIntExtra("direction",0).coerceIn(0,2);running=true;live.set(true);mixer.single=media;mixer.publicMix=speakerMode==1;mixer.selectedChannel=if(speakerMode==2)0 else null;mixer.clear()
            configurePlayer()
            if(local){localActive=true;prepareLocal()}else{configureRecorder();openSessions()}
            handler.postDelayed(watchdog,1000)
        }catch(_:Exception){stopAll("启动失败：检查权限、Key、音频设备或捕获授权（需16/44.1/48k PCM16单声道）")}
    }
    private fun notice():Notification{
        val stop=PendingIntent.getService(this,12,Intent(this,TranslateService::class.java).setAction(STOP),PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val open=PendingIntent.getActivity(this,13,Intent(this,MainActivity::class.java),PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this,"translator").setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("Live Translator").setContentText("翻译运行中，点击可返回控制页").setContentIntent(open)
            .setOngoing(true).addAction(Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel,"结束",stop).build()).build()
    }
    private fun isHeadphone(d:AudioDeviceInfo):Boolean{
        val type=d.type
        return type==AudioDeviceInfo.TYPE_BLUETOOTH_A2DP||type==AudioDeviceInfo.TYPE_WIRED_HEADPHONES||
            type==AudioDeviceInfo.TYPE_WIRED_HEADSET||type==AudioDeviceInfo.TYPE_USB_HEADSET||
            (Build.VERSION.SDK_INT>=31&&type==AudioDeviceInfo.TYPE_BLE_HEADSET)
    }
    private fun configurePlayer(){
        val t=SpeakerPlatform.createTrack()
        if(!media){
            val preferred=requireNotNull(wantedRoute())
            if(!t.setPreferredDevice(preferred)){t.release();error("route preference rejected")}
            routeDeadline=SystemClock.elapsedRealtime()+3000
        }
        audio=t;t.addOnRoutingChangedListener(routeListener,handler);t.play()
        renderThread=Thread({
            try{
                var previousDirection=direction
                var lastAudible=0L
                while(live.get()&&audio===t){
                    if(paused){Thread.sleep(40);continue}
                    if(previousDirection!=direction){mixer.clear();previousDirection=direction}
                    mixer.swapped=swap;mixer.gainA=if(media||direction!=2)volumeA else 0f;mixer.gainB=if(direction!=1)volumeB else 0f
                    val now=SystemClock.elapsedRealtime()
                    if(speakerMode==2&&routeOK(t)){
                        val next=AlternateSpeaker.next(selectedChannel,mixer.a.queued(),mixer.b.queued(),now-lastAudible<=700)
                        if(next!=selectedChannel){
                            t.pause();t.flush()
                            selectedChannel=next;mixer.selectedChannel=next
                            routeDeadline=now+3000
                            val preferred=requireNotNull(wantedRoute())
                            require(t.setPreferredDevice(preferred))
                            t.play()
                        }
                    }
                    // Until Android reports the requested route, send only silence,
                    // and keep both PCM queues intact.
                    val ok=routeOK(t)
                    if(!ok&&now>routeDeadline)throw IllegalStateException("route")
                    val out=if(ok)mixer.render(480)else ShortArray(960)
                    if(out.any{abs(it.toInt())>32}){
                        lastAudible=now
                        if(speakerMode==1||(speakerMode==2&&selectedChannel==1))lastPublicPCM=now
                    }
                    if(!SpeakerPlatform.writeBlock(t,out,{live.get()&&audio===t&&!paused},{routeOK(t)}))continue
                    droppedSamples=mixer.a.dropped+mixer.b.dropped
                }
            }catch(_:Exception){if(live.get()&&audio===t)handler.post{stopAll("译文音频播放失败")}}
        },"translated-audio").apply{start()}
    }
    private fun validRoute(route:AudioDeviceInfo?):Boolean =
        route!=null&&isHeadphone(route)&&(route.channelCounts.isEmpty()||route.channelCounts.any{it>=2})
    private fun updateRoute(){
        if(!media&&live.get()&&!paused){
            val t=audio?:return
            if(!routeOK(t)&&SystemClock.elapsedRealtime()>routeDeadline)stopAll("输出路由不符合当前模式，已停止以防误播；请检查耳机与扬声器")
        }
    }
    @Suppress("MissingPermission")
    private fun configureRecorder(){
        var selected:AudioRecord?=null
        var actualRate=16000
        for(rate in listOf(16000,48000,44100)){
            var candidate:AudioRecord?=null
            try{
                val min=AudioRecord.getMinBufferSize(rate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT)
                require(min>0)
                val builder=AudioRecord.Builder().setAudioFormat(AudioFormat.Builder().setSampleRate(rate)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build())
                    .setBufferSizeInBytes(maxOf(min*2,rate*2/5))
                if(media){
                    val config=AudioPlaybackCaptureConfiguration.Builder(requireNotNull(projection))
                        .addMatchingUsage(AudioAttributes.USAGE_MEDIA).addMatchingUsage(AudioAttributes.USAGE_GAME)
                        .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).excludeUid(applicationInfo.uid).build()
                    builder.setAudioPlaybackCaptureConfig(config)
                }else builder.setAudioSource(MediaRecorder.AudioSource.MIC)
                val c=builder.build();candidate=c
                require(c.state==AudioRecord.STATE_INITIALIZED&&c.audioFormat==AudioFormat.ENCODING_PCM_16BIT&&c.channelCount==1&&c.sampleRate in setOf(16000,44100,48000))
                if(!media){
                    val builtIn=audioManager.getDevices(AudioManager.GET_DEVICES_INPUTS).firstOrNull{it.type==AudioDeviceInfo.TYPE_BUILTIN_MIC}
                    if(builtIn!=null)c.setPreferredDevice(builtIn)
                }
                c.startRecording();require(c.recordingState==AudioRecord.RECORDSTATE_RECORDING)
                selected=c;actualRate=c.sampleRate;break
            }catch(_:Exception){try{candidate?.release()}catch(_:Exception){}}
        }
        val r=selected?:throw IllegalStateException("Unsupported PCM capture format")
        recorder=r
        lastInput=SystemClock.elapsedRealtime()
        captureThread=Thread({
            val input=ByteArray(actualRate*2/10)
            val framer=InputFramer(actualRate){frame ->
                var peak=0
                for(i in frame.indices step 2){val s=((frame[i].toInt()and 255)or(frame[i+1].toInt() shl 8)).toShort().toInt();peak=maxOf(peak,abs(s))}
                inputPeak=peak
                if(peak>32)lastInput=SystemClock.elapsedRealtime()
                val cur=currentSockets
                val gated=speakerMode!=0&&SystemClock.elapsedRealtime()-lastPublicPCM<=700
                if(gated)inputPeak=0
                if(live.get()&&!paused&&recorder===r&&cur.isNotEmpty()&&cur.all{it.isReady}){
                    val payload=if(gated)ByteArray(frame.size)else frame
                    cur.forEach{it.send(payload)}
                }
            }
            try{
                while(live.get()&&!paused&&recorder===r){
                    val read=r.read(input,0,input.size,AudioRecord.READ_BLOCKING)
                    if(read<=0)throw IllegalStateException("read")
                    if(!media&&r.routedDevice?.type==AudioDeviceInfo.TYPE_BLUETOOTH_SCO){handler.post{stopAll("蓝牙麦克风切换到 SCO 单声道，请使用手机内置麦克风")};break}
                    framer.push(input,read)
                }
            }catch(_:Exception){if(live.get()&&!paused&&recorder===r)handler.post{stopAll("PCM 采集失败，检查系统授权和来源音频")}}
        },"pcm-capture").apply{start()}
    }
    private fun prepareLocal(){
        val uri=requireNotNull(localUri)
        localPrepared=false;localCompleted=false;localSeeking=false;localPositionMs=0;localDurationMs=0
        status="正在打开本地非 DRM 媒体"
        val p=MediaPlayer();localPlayer=p
        p.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
            .setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build())
        p.setSurface(localSurface?.takeIf{it.isValid})
        p.setVolume(originalGain,originalGain)
        p.setDataSource(this,uri)
        p.setOnPreparedListener { player ->
            if(!live.get()||localPlayer!==player)return@setOnPreparedListener
            try{
                // MediaPlayer's DRM metadata is a rejection condition. No DRM API setup.
                if(player.drmInfo!=null){stopAll("受 DRM 保护的媒体不支持");return@setOnPreparedListener}
                localPrepared=true;localDurationMs=player.duration.coerceAtLeast(0)
                if(!paused)openSessions()
            }catch(_:Exception){stopAll("读取本地媒体失败")}
        }
        p.setOnErrorListener { player,_,_ ->
            if(live.get()&&localPlayer===player)stopAll("本地媒体不支持或播放失败（不绕过 DRM）");true
        }
        p.setOnSeekCompleteListener { player ->
            if(!live.get()||localPlayer!==player)return@setOnSeekCompleteListener
            localSeeking=false;localPositionMs=player.currentPosition
            if(!paused)openSessions()
        }
        p.setOnCompletionListener { player ->
            if(live.get()&&localPlayer===player){
                localCompleted=true;localPositionMs=localDurationMs
                status="原声播放完成，等待最后译文"
                // Wait for final server output; decoder remains bounded while source reaches EOF.
                handler.postDelayed({if(live.get()&&localPlayer===player&&localCompleted)stopAll("本地媒体翻译结束")},10000)
            }
        }
        p.prepareAsync()
    }
    private fun playLocal(){
        val p=localPlayer?:return
        if(!localPrepared||localSeeking||localCompleted||localDecoder!=null||paused)return
        try{
            val begin=p.currentPosition.coerceAtLeast(0)
            val epoch=++decodeEpoch
            val gen=generation;val uri=requireNotNull(localUri)
            p.setVolume(originalGain,originalGain);p.start()
            val worker=LocalMediaDecoder(this,uri,begin,{try{p.currentPosition}catch(_:Exception){begin}},
                {frame->
                    if(live.get()&&!paused&&epoch==decodeEpoch&&gen==generation){
                        var peak=0
                        for(i in frame.indices step 2){val v=((frame[i].toInt()and 255)or(frame[i+1].toInt()shl 8)).toShort().toInt();peak=maxOf(peak,abs(v))}
                        inputPeak=peak
                        currentSockets.firstOrNull()?.send(frame)
                    }
                },
                {handler.post{if(epoch==decodeEpoch&&gen==generation&&live.get()){currentSockets.firstOrNull()?.finishInput();status="音轨输入完成；播放最后译文"}}},
                {handler.post{if(epoch==decodeEpoch&&gen==generation&&live.get())stopAll("无法解码该媒体音轨、格式不支持或内容受保护")}}
            )
            localDecoder=worker;worker.start()
        }catch(_:Exception){stopAll("本地媒体启动失败")}
    }
    private fun pauseLocal(){
        decodeEpoch++;localDecoder?.stop();localDecoder=null
        try{if(localPrepared&&localPlayer?.isPlaying==true)localPlayer?.pause()}catch(_:Exception){}
    }
    private fun seekLocal(delta:Int){
        val p=localPlayer?:return
        if(!localPrepared||localSeeking||localCompleted)return
        try{
            val target=(p.currentPosition.toLong()+delta).coerceIn(0L,(localDurationMs-1).coerceAtLeast(0).toLong())
            closeSessions();pauseLocal();mixer.clear()
            audio?.pause();audio?.flush();if(!paused)audio?.play()
            localSeeking=true;status="正在跳转；旧译文队列已清空"
            p.seekTo(target,MediaPlayer.SEEK_CLOSEST)
        }catch(_:Exception){stopAll("本地媒体跳转失败")}
    }
    private fun releaseLocal(){
        pauseLocal();val p=localPlayer;localPlayer=null
        try{p?.reset();p?.release()}catch(_:Exception){}
        localPrepared=false;localSeeking=false;localCompleted=false;localActive=false;localUri=null
    }
    private fun openSessions(){
        if(!live.get()||paused)return
        val apiKey=key?:return stopAll("没有 API Key")
        closeSessions()
        val gen=++generation;connectedAt=SystemClock.elapsedRealtime()
        consecutiveReadySince=0;status=if(attempts>0)"正在重连" else "正在连接 Gemini Live"
        val langs=Languages.channels(media,direction,languageA,languageB)
        sockets=langs.map{(i,l)->LiveSocket(apiKey,l,direct,object:LiveSocket.Listener{
            override fun ready(){handler.post{if(gen==generation&&live.get()&&!paused&&sockets.all{it.isReady}){status="已连接；正在等待真实语音/译文音频";consecutiveReadySince=SystemClock.elapsedRealtime();if(local)playLocal()}}}
            override fun pcm(bytes:ByteArray){if(gen!=generation||!live.get()||paused)return
                if(!media&&direction!=0&&direction!=i+1)return
                val queue=if(i==0)mixer.a else mixer.b
                if(speakerMode!=0)queue.pushTranslation(bytes)else queue.push(bytes)
                receivedBytes+=bytes.size
            }
            override fun text(input:String?,output:String?,finished:Boolean){
                if(gen!=generation||!live.get()||paused)return
                if(i==langs.first().first&&input!=null)sourceText=(sourceText+input).takeLast(1800)
                if(output!=null){if(i==0)transcriptA=(transcriptA+output).takeLast(1800)else transcriptB=(transcriptB+output).takeLast(1800)}
                if(finished){if(i==langs.first().first)sourceText+="\n";if(i==0)transcriptA+="\n" else transcriptB+="\n"}
            }
            override fun failed(message:String,retry:Boolean){handler.post{if(gen==generation&&live.get()&&!paused)recover(message,retry)}}
        })}
        currentSockets=sockets
        sockets.forEach{s->network.execute{s.start()}}
    }
    private fun recover(message:String,retry:Boolean){
        closeSessions();mixer.clear();if(local)pauseLocal()
        if(!retry||attempts>=4){stopAll(message);return}
        attempts++;status="$message；重连 $attempts/4"
        val gen=generation
        handler.postDelayed({if(live.get()&&!paused&&gen==generation)openSessions()},(1L shl attempts)*1000)
    }
    private val watchdog=object:Runnable{
        override fun run(){
            if(!live.get())return
            if(!paused){
                val now=SystemClock.elapsedRealtime()
                if(sockets.isNotEmpty()){
                    if(sockets.any{!it.isReady}&&now-connectedAt>30000)recover("握手超时",true)
                    else if(sockets.all{it.isReady}&&now-connectedAt>(if(direct)55L else 8L)*60*1000)recover("预防会话截止轮换",true)
                    else if(consecutiveReadySince!=0L&&now-consecutiveReadySince>60000)attempts=0
                }
                if(local){
                    try{localPositionMs=localPlayer?.currentPosition?:0}catch(_:Exception){}
                    captureWarning="内置媒体：原声和译文独立音量；译文可能滞后"
                }else if(media)captureWarning=if(now-lastInput>8000)"无明显音频：来源可能静音或不允许捕获；不代表能够破解保护" else if(canDuck)"已请求 Ducking；来源 App 是否响应未知" else ""
                else if(now-connectedAt>1500){updateRoute();if(speakerMode!=0)captureWarning=if(now-lastPublicPCM<=700)"外放中，防回声暂时暂停收音" else if(speakerMode==2)"自动交替输出：${if(selectedChannel==0)"耳机" else "扬声器"}" else "双向外放；收音中"}
            }
            if(live.get())handler.postDelayed(this,1000)
        }
    }
    private fun requestDuck(){
        val r=AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK)
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).build())
            .setOnAudioFocusChangeListener{ }.build()
        val result=audioManager.requestAudioFocus(r)
        if(result==AudioManager.AUDIOFOCUS_REQUEST_GRANTED){focusRequest=r;canDuck=true;captureWarning="已请求 Ducking；来源 App 是否降低原声未知"}
        else captureWarning="系统未接受 Ducking 请求"
    }
    private fun releaseFocus(){focusRequest?.let{audioManager.abandonAudioFocusRequest(it)};focusRequest=null;canDuck=false}
    private fun closeSessions(){generation++;currentSockets=emptyList();sockets.forEach{it.stop()};sockets=emptyList()}
    private fun releaseRecorder(){
        val r=recorder;recorder=null
        try{r?.stop()}catch(_:Exception){}
        try{r?.release()}catch(_:Exception){}
        captureThread?.interrupt();captureThread=null
    }
    private fun stopAll(reason:String){
        live.set(false);running=false;paused=false;handler.removeCallbacksAndMessages(null);closeSessions();releaseRecorder()
        releaseLocal()
        val t=audio;audio=null
        try{t?.removeOnRoutingChangedListener(routeListener);t?.stop();t?.release()}catch(_:Exception){}
        renderThread?.interrupt();renderThread=null
        val p=projection;projection=null
        try{projectionCallback?.let{p?.unregisterCallback(it)};p?.stop()}catch(_:Exception){}
        projectionCallback=null;releaseFocus()
        if(modeChanged){audioManager.mode=originalMode;modeChanged=false}
        mixer.clear();key=null;inputPeak=0;status=reason
        stopForeground(STOP_FOREGROUND_REMOVE);stopSelf()
    }
    override fun onTaskRemoved(rootIntent:Intent?){stopAll("应用已关闭");super.onTaskRemoved(rootIntent)}
    override fun onDestroy(){if(live.get())stopAll("服务已结束");network.shutdownNow();super.onDestroy()}
}
