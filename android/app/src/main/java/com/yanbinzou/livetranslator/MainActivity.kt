package com.yanbinzou.livetranslator

import android.Manifest
import android.app.Activity
import android.content.*
import android.content.pm.PackageManager
import android.media.*
import android.media.projection.MediaProjectionManager
import android.os.*
import android.text.InputType
import android.view.ViewGroup
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.net.Uri
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.content.res.ColorStateList
import android.widget.*
import java.util.concurrent.Executors
import kotlin.math.sin

class MainActivity:Activity() {
    private lateinit var box:KeyStoreBox
    private lateinit var column:LinearLayout
    private lateinit var keyInput:EditText
    private lateinit var state:TextView
    private lateinit var captions:TextView
    private lateinit var statusKey:TextView
    private lateinit var langA:Spinner
    private lateinit var langB:Spinner
    private lateinit var direct:CheckBox
    private lateinit var consent:CheckBox
    private lateinit var sourceMode:Spinner
    private lateinit var testResult:TextView
    private lateinit var start:Button
    private val langs=Languages.codes
    private lateinit var root: LinearLayout
    private lateinit var settingsPanel: LinearLayout
    private lateinit var homePanel: LinearLayout
    private lateinit var setupHeading: TextView
    private lateinit var homeTitle: TextView
    private lateinit var homeSubtitle: TextView
    private lateinit var timerLabel: TextView
    private lateinit var level: ProgressBar
    private lateinit var pauseButton: Button
    private lateinit var settingsButton: Button
    private lateinit var originalCard: LinearLayout
    private lateinit var earCard: LinearLayout
    private lateinit var localCard: LinearLayout
    private lateinit var externalCard: LinearLayout
    private lateinit var captionRight: TextView
    private lateinit var captionLeft: TextView
    private lateinit var d: Spinner
    private lateinit var prefs: SharedPreferences
    private var sessionSince=0L
    private var requestedAt=0L
    private var showingSettings=false
    private var intro=false
    private var launchPending=false
    private val ink=Color.rgb(231,240,250)
    private val muted=Color.rgb(151,170,194)
    private val bg=Color.rgb(13,22,35)
    private val card=Color.rgb(25,39,58)
    private val accent=Color.rgb(91,170,255)
    private var scroll:ScrollView?=null
    private lateinit var connectionPanel:LinearLayout
    private lateinit var languagesPanel:LinearLayout
    private lateinit var advancedPanel:LinearLayout
    private lateinit var nextStep:Button
    private var introPage=0
    private val gainASliders=mutableListOf<SeekBar>()
    private fun dp(n:Int)=(n*resources.displayMetrics.density+0.5f).toInt()
    private val handler=Handler(Looper.getMainLooper())
    private val worker=Executors.newSingleThreadExecutor()
    private var probe:LiveSocket?=null
    private var probeEpoch=0
    private var pendingMedia=false
    private var pendingLocal=false
    private lateinit var video:SurfaceView
    private var destroyed=false
    private var testingStereo=false

    override fun onCreate(savedInstanceState:Bundle?){
        super.onCreate(savedInstanceState)
        box=KeyStoreBox(this);title="Live Translator"
        prefs=getSharedPreferences("v2.settings",MODE_PRIVATE)
        window.statusBarColor=bg;window.navigationBarColor=bg
        root=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL;setPadding(dp(20),dp(20),dp(20),dp(28));setBackgroundColor(bg)}
        scroll=ScrollView(this).apply{isFillViewport=true;addView(root);setBackgroundColor(bg)}
        setContentView(scroll)
        homePanel=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL}
        settingsPanel=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL}
        root.addView(homePanel);root.addView(settingsPanel)
        column=settingsPanel
        setupHeading=text("首次使用 · 配置翻译",27f)
        text("只需配置一次。音频直接发往 Google，无开发者服务器。")
        connectionPanel=newCard(settingsPanel);column=connectionPanel
        section("01 · 连接与隐私")
        consent=CheckBox(this).apply{text="已告知谈话参与者，并同意发送音频给 Google";isChecked=prefs.getBoolean("consent",false);setOnCheckedChangeListener{_,allowed->prefs.edit().putBoolean("consent",allowed).apply();if(!allowed)stopServiceNow()}};column.addView(consent)
        text("免费层数据可能用于产品改进；付费项目可能产生费用。字幕仅本次会话保留。")
        keyInput=EditText(this).apply{
            hint="Google AI Studio API Key"
            inputType=InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
            isSingleLine=true;importantForAutofill=View.IMPORTANT_FOR_AUTOFILL_NO
        };column.addView(keyInput)
        val reveal=CheckBox(this).apply{text="显示正在输入的 Key";setOnCheckedChangeListener{_,checked->keyInput.inputType=InputType.TYPE_CLASS_TEXT or if(checked)InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD else InputType.TYPE_TEXT_VARIATION_PASSWORD;keyInput.setSelection(keyInput.length())}}
        column.addView(reveal)
        statusKey=text("")
        button("安全保存 Key"){
            if(TranslateService.running||launchPending){toast("请先停止翻译");return@button}
            try{box.save(keyInput.text.toString());keyInput.text.clear();reveal.isChecked=false;keyStatus()}catch(_:Exception){toast("保存失败：输入为空或本机安全存储异常")}
        }
        button("获取 Key（官方网页）"){openUrl("https://aistudio.google.com/app/apikey")}
        button("测试连接"){testHandshake()}
        testResult=text("连接尚未验证")
        keyStatus()
        nextStep=button("下一步 · 选择语言",true){
            if(!hasKey()){toast("请先保存 API Key");return@button}
            if(!consent.isChecked){toast("请先确认音频处理同意");return@button}
            introPage=1;showSettings(true)
        }
        languagesPanel=newCard(settingsPanel);column=languagesPanel
        section("02 · 默认场景与语言")
        sourceMode=spinner(listOf("双耳面对面","外部 App 音频","本地音视频","双方扬声器","耳机 + 扬声器"))
        sourceMode.setSelection(prefs.getInt("mode",0).coerceIn(0,4))
        text("我的语言 / 媒体译文语言")
        langA=spinner(Languages.labels);langA.setSelection(Languages.index(prefs.getString("langA","zh-Hans"),0))
        text("对方语言（对话模式）")
        langB=spinner(Languages.labels);langB.setSelection(Languages.index(prefs.getString("langB","en"),2))
        d=spinner(listOf("自动双向","仅播放我的译文","仅播放对方的译文"))
        d.setSelection(prefs.getInt("direction",0).coerceIn(0,2))
        button("测试左右耳分离"){stereoTest()}
        text("双方扬声器：两路译文均外放。耳机 + 扬声器：译给我走耳机，译给对方走手机，自动交替；外放时暂停收音防回声。")
        button("上一步"){introPage=0;showSettings(true)}.apply{tag="introBack"}
        advancedPanel=newCard(settingsPanel);column=advancedPanel
        section("03 · 高级连接")
        text("专用翻译模型：Gemini 4 Live Translate")
        direct=CheckBox(this).apply{text="直接 Key 连接（兼容模式）";isChecked=prefs.getBoolean("direct",false)};column.addView(direct)
        text("默认使用短期凭证；兼容模式在 Google WSS URL 中使用 Key。")
        button("查看项目额度"){openUrl("https://aistudio.google.com/rate-limit")}
        button("删除 Key"){
            if(TranslateService.running||launchPending){toast("请先停止翻译");return@button}
            probe?.stop();probe=null;probeEpoch++;try{box.delete();keyInput.text.clear();keyStatus();testResult.text="Key 已删除"}catch(_:Exception){toast("删除失败")}
        }
        column=settingsPanel
        val done=button("完成 · 返回首页",true){
            if(!TranslateService.running){if(!validSettings())return@button;saveSettings()}
            prefs.edit().putBoolean("introDone",true).apply();intro=false;showSettings(false)
        };done.tag="done"

        column=homePanel
        val top=LinearLayout(this).apply{gravity=Gravity.CENTER_VERTICAL;orientation=LinearLayout.HORIZONTAL}
        top.addView(TextView(this).apply{text="Live Translator";textSize=23f;setTextColor(ink);typeface=Typeface.DEFAULT_BOLD},LinearLayout.LayoutParams(0,-2,1f))
        settingsButton=Button(this).apply{text="⚙ 设置";isAllCaps=false;setOnClickListener{if(TranslateService.running||launchPending)toast("停止后可调整设置")else showSettings(true)}}
        top.addView(settingsButton);column.addView(top)
        homeTitle=text("双耳同传",30f);homeTitle.gravity=Gravity.CENTER
        homeSubtitle=text("",16f);homeSubtitle.gravity=Gravity.CENTER
        val parent=column
        column=newCard(parent)
        text("◉  实时翻译",18f)
        timerLabel=text("00:00",34f);timerLabel.gravity=Gravity.CENTER;timerLabel.typeface=Typeface.MONOSPACE
        state=text("待机",14f);state.gravity=Gravity.CENTER
        level=ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal).apply{max=100;progressTintList=ColorStateList.valueOf(accent)}
        column.addView(level)
        start=button("▶  开始翻译",true){
            if(TranslateService.running){stopServiceNow()}else if(!launchPending){begin()}
        }
        pauseButton=button("暂停"){command(if(TranslateService.paused)TranslateService.RESUME else TranslateService.PAUSE)}
        column=parent
        earCard=newCard(parent);column=earCard
        text("耳机声道",20f)
        button("⇄  交换左右耳"){TranslateService.swap=!TranslateService.swap;prefs.edit().putBoolean("swap",TranslateService.swap).apply();updateHomeLabels()}
        slider("我的译文",prefs.getInt("gainA",100)){TranslateService.volumeA=it;prefs.edit().putInt("gainA",(it*100).toInt()).apply()}
        slider("对方译文",prefs.getInt("gainB",100)){TranslateService.volumeB=it;prefs.edit().putInt("gainB",(it*100).toInt()).apply()}
        earCard.visibility=View.GONE
        originalCard=newCard(parent);column=originalCard
        text("音频混合",20f)
        slider("译文音量",prefs.getInt("gainA",100)){TranslateService.volumeA=it;prefs.edit().putInt("gainA",(it*100).toInt()).apply()}
        localCard=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL};column.addView(localCard);column=localCard
        slider("原声音量",prefs.getInt("original",10)){TranslateService.originalGain=it;prefs.edit().putInt("original",(it*100).toInt()).apply();if(TranslateService.localActive)command(TranslateService.GAIN)}
        video=SurfaceView(this).apply {
            layoutParams=LinearLayout.LayoutParams(-1,dp(190))
            holder.addCallback(object:SurfaceHolder.Callback {
                override fun surfaceCreated(h:SurfaceHolder){TranslateService.localSurface=h.surface;if(TranslateService.localActive)command(TranslateService.SURFACE)}
                override fun surfaceChanged(h:SurfaceHolder,format:Int,width:Int,height:Int){TranslateService.localSurface=h.surface;if(TranslateService.localActive)command(TranslateService.SURFACE)}
                override fun surfaceDestroyed(h:SurfaceHolder){TranslateService.localSurface=null;if(TranslateService.localActive)command(TranslateService.SURFACE)}
            })
        }
        column.addView(video)
        val seeks=LinearLayout(this).apply{orientation=LinearLayout.HORIZONTAL}
        seeks.addView(Button(this).apply{text="↶ 10 秒";setOnClickListener{seek(-10000)}},LinearLayout.LayoutParams(0,-2,1f))
        seeks.addView(Button(this).apply{text="10 秒 ↷";setOnClickListener{seek(10000)}},LinearLayout.LayoutParams(0,-2,1f));column.addView(seeks)
        column=originalCard
        externalCard=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL};column.addView(externalCard);column=externalCard
        button("尝试降低外部原声"){command(TranslateService.DUCK)}
        text("外部 App 的原声音量由系统/来源 App 管理，不保证可独立控制。")
        column=newCard(parent);text("原文",18f);captions=text("等待语音…",18f);captions.setTextIsSelectable(true)
        column=newCard(parent);text("译文",18f);captionLeft=text("等待语音…",18f);captionLeft.setTextColor(accent);captionLeft.setTextIsSelectable(true)
        column=newCard(parent);text("对方译文",18f);captionRight=text("等待语音…",18f);captionRight.setTextColor(Color.rgb(109,224,187));captionRight.setTextIsSelectable(true)
        column=parent;text("字幕仅本次会话内保留",12f)
        TranslateService.swap=prefs.getBoolean("swap",false)
        TranslateService.direction=d.selectedItemPosition
        intro=!TranslateService.running&&(!prefs.getBoolean("introDone",false)||!hasKey()||!consent.isChecked)
        showSettings(intro)
        updateHomeLabels()
        handler.post(refresh)
    }
    private fun hasKey()=try{!box.load().isNullOrBlank()}catch(_:Exception){false}
    private fun validSettings():Boolean {
        if(!hasKey()){toast("请先保存 API Key");return false}
        if(!consent.isChecked){toast("请先确认音频处理同意");return false}
        if(sourceMode.selectedItemPosition !in 1..2&&langA.selectedItemPosition==langB.selectedItemPosition){toast("请选择两种不同语言");return false}
        return true
    }
    private fun saveSettings(){
        prefs.edit().putInt("mode",sourceMode.selectedItemPosition).putString("langA",langs[langA.selectedItemPosition])
            .putString("langB",langs[langB.selectedItemPosition]).putBoolean("direct",direct.isChecked)
            .putInt("direction",d.selectedItemPosition).apply()
        TranslateService.direction=d.selectedItemPosition
    }
    private fun showSettings(show:Boolean){
        showingSettings=show
        homePanel.visibility=if(show)View.GONE else View.VISIBLE
        settingsPanel.visibility=if(show)View.VISIBLE else View.GONE
        setupHeading.text=if(intro)"首次使用 · ${introPage+1}/2" else "设置"
        connectionPanel.visibility=if(!intro||introPage==0)View.VISIBLE else View.GONE
        languagesPanel.visibility=if(!intro||introPage==1)View.VISIBLE else View.GONE
        advancedPanel.visibility=if(!intro||introPage==0)View.VISIBLE else View.GONE
        nextStep.visibility=if(intro)View.VISIBLE else View.GONE
        languagesPanel.findViewWithTag<View>("introBack")?.visibility=if(intro)View.VISIBLE else View.GONE
        settingsPanel.findViewWithTag<View>("done")?.visibility=if(!intro||introPage==1)View.VISIBLE else View.GONE
        if(!show){keyInput.text.clear();updateHomeLabels()}
        scroll?.post{scroll?.scrollTo(0,0)}
    }
    private fun updateHomeLabels(){
        val mode=sourceMode.selectedItemPosition
        homeTitle.text=when(mode){1->"外部音频同传";2->"本地媒体同传";3->"双方扬声器";4->"耳机 + 扬声器";else->"双耳同传"}
        val a=Languages.labels[langA.selectedItemPosition.coerceAtLeast(0)]
        val b=Languages.labels[langB.selectedItemPosition.coerceAtLeast(0)]
        homeSubtitle.text=if(mode==0)"${if(TranslateService.swap)"右耳" else "左耳"} · $a   ⇄   $b · ${if(TranslateService.swap)"左耳" else "右耳"}" else if(mode>=3)"$a ⇄ $b" else "自动识别 → $a"
        earCard.visibility=if(mode==0||mode>=3)View.VISIBLE else View.GONE
        originalCard.visibility=if(mode in 1..2)View.VISIBLE else View.GONE
        localCard.visibility=if(mode==2)View.VISIBLE else View.GONE
        externalCard.visibility=if(mode==1)View.VISIBLE else View.GONE
        (captionRight.parent as? View)?.visibility=if(mode==0||mode>=3)View.VISIBLE else View.GONE
    }
    private fun openUrl(url:String){try{startActivity(Intent(Intent.ACTION_VIEW,Uri.parse(url)))}catch(_:Exception){toast("无法打开浏览器")}}
    private fun keyStatus(){
        statusKey.text=try{if(box.load().isNullOrBlank())"Key 未设置" else "Key 已安全保存（不显示内容）"}catch(_:Exception){"Key 无法解密，请删除后重新填写"}
    }
    private fun testHandshake(){
        if(TranslateService.running){toast("请先结束翻译");return}
        val k=try{box.load()}catch(_:Exception){null}
        if(k.isNullOrBlank()){toast("先安全保存 Key");return}
        val lang=langs[langA.selectedItemPosition]
        probe?.stop();val gen=++probeEpoch
        testResult.text="正在真实连接…"
        val socket=LiveSocket(k,lang,direct.isChecked,object:LiveSocket.Listener{
            override fun ready(){handler.post{if(gen==probeEpoch&&!destroyed){testResult.text="真实 setupComplete 成功；尚未进行语音翻译验收";probe?.stop();probe=null;probeEpoch++}}}
            override fun pcm(bytes:ByteArray){}
            override fun text(input:String?,output:String?,finished:Boolean){}
            override fun failed(message:String,retry:Boolean){handler.post{if(gen==probeEpoch&&!destroyed){testResult.text=message;probe=null;probeEpoch++}}}
        })
        probe=socket;worker.execute{socket.start()}
        handler.postDelayed({if(gen==probeEpoch&&!destroyed){probe?.stop();probe=null;probeEpoch++;testResult.text="握手超时，未验证成功"}},30000)
    }
    private fun begin(){
        if(TranslateService.running||launchPending){return}
        if(testingStereo){toast("请等待声道测试结束");return}
        if(!validSettings()){showSettings(true);return}
        saveSettings()
        pendingMedia=sourceMode.selectedItemPosition==1
        pendingLocal=sourceMode.selectedItemPosition==2
        if(!pendingMedia&&!pendingLocal&&langA.selectedItemPosition==langB.selectedItemPosition){toast("双向模式请选择不同语言");return}
        if(!pendingLocal&&checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
            requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO),10);return
        }
        askProjectionOrStart()
    }
    private fun askProjectionOrStart(){
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS),11)
        }else if(pendingLocal){chooseMedia()}else if(pendingMedia){
            @Suppress("DEPRECATION")
            startActivityForResult(getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent(),12)
        }else launch(false,null)
    }
    override fun onRequestPermissionsResult(requestCode:Int,permissions:Array<String>,grantResults:IntArray){
        super.onRequestPermissionsResult(requestCode,permissions,grantResults)
        if(requestCode==10){
            if(grantResults.isNotEmpty()&&grantResults[0]==PackageManager.PERMISSION_GRANTED)askProjectionOrStart() else toast("需要录音权限")
        }else if(requestCode==11){
            if(pendingLocal){chooseMedia()}else if(pendingMedia){@Suppress("DEPRECATION") startActivityForResult(getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent(),12)}
            else launch(false,null)
        }
    }
    @Deprecated("Android Activity result compatibility")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?){
        super.onActivityResult(requestCode,resultCode,data)
        if(requestCode==12){
            if(resultCode==RESULT_OK&&data!=null)launch(true,data)else toast("未取得系统捕获授权")
        }else if(requestCode==14){
            val uri=data?.data
            if(resultCode==RESULT_OK&&uri!=null&&uri.scheme=="content")launch(false,null,uri)else toast("未选择本地媒体")
        }
    }
    @Suppress("DEPRECATION")
    private fun chooseMedia(){
        try{
            val i=Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("*/*").putExtra(Intent.EXTRA_MIME_TYPES,arrayOf("audio/*","video/*"))
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            startActivityForResult(i,14)
        }catch(_:Exception){toast("当前设备没有可用的文件选择器")}
    }
    private fun seek(delta:Int){
        if(TranslateService.localActive)startService(Intent(this,TranslateService::class.java).setAction(TranslateService.SEEK).putExtra("delta",delta))
        else toast("请先启动内置播放器")
    }
    private fun launch(media:Boolean,projectionData:Intent?,localUri:Uri?=null){
        probe?.stop();probe=null;probeEpoch++
        val i=Intent(this,TranslateService::class.java).setAction(TranslateService.START)
            .putExtra("direction",if(sourceMode.selectedItemPosition>=3)0 else d.selectedItemPosition)
            .putExtra("speakerMode",if(sourceMode.selectedItemPosition>=3)sourceMode.selectedItemPosition-2 else 0)
            .putExtra("media",media).putExtra("local",localUri!=null).putExtra("direct",direct.isChecked)
            .putExtra("langA",langs[langA.selectedItemPosition]).putExtra("langB",langs[langB.selectedItemPosition])
        if(localUri!=null){i.data=localUri;i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)}
        if(projectionData!=null)i.putExtra("projectionData",projectionData).putExtra("resultCode",RESULT_OK)
        try{launchPending=true;requestedAt=SystemClock.elapsedRealtime();startForegroundService(i)}catch(_:Exception){launchPending=false;toast("无法启动前台翻译服务")}
    }
    private fun command(action:String){if(TranslateService.running)startService(Intent(this,TranslateService::class.java).setAction(action))else toast("翻译未运行")}
    private fun stopServiceNow(){if(TranslateService.running)command(TranslateService.STOP)}
    private val refresh=object:Runnable{
        override fun run(){
            if(destroyed)return
            val running=TranslateService.running
            val now=SystemClock.elapsedRealtime()
            if(running){launchPending=false;if(sessionSince==0L)sessionSince=now}
            else if(!launchPending||now-requestedAt>5000){launchPending=false;sessionSince=0L}
            start.text=if(running)"■  停止翻译" else if(launchPending)"连接中…" else "▶  开始翻译"
            start.isEnabled=!launchPending
            settingsButton.isEnabled=!running&&!launchPending
            pauseButton.visibility=if(running)View.VISIBLE else View.GONE
            pauseButton.text=if(TranslateService.paused)"继续" else "暂停"
            val secs=if(sessionSince==0L)0L else (now-sessionSince)/1000
            timerLabel.text=String.format(java.util.Locale.ROOT,"%02d:%02d",secs/60,secs%60)
            level.progress=(TranslateService.inputPeak*100/32768).coerceIn(0,100)
            state.text=TranslateService.status+if(TranslateService.captureWarning.isNotEmpty())"\n"+TranslateService.captureWarning else ""
            if(TranslateService.localActive)state.append("\n媒体：${TranslateService.localPositionMs/1000} / ${TranslateService.localDurationMs/1000} 秒")
            captions.text=TranslateService.sourceText.ifBlank{"等待语音…"}
            captionLeft.text=TranslateService.transcriptA.ifBlank{"等待语音…"}
            captionRight.text=TranslateService.transcriptB.ifBlank{"等待语音…"}
            handler.postDelayed(this,350)
        }
    }
    private fun stereoTest(){
        if(TranslateService.running||testingStereo){toast("请先结束当前音频");return}
        val am=getSystemService(AudioManager::class.java)
        val preferred=am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstOrNull{it.type in listOf(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,AudioDeviceInfo.TYPE_WIRED_HEADSET,AudioDeviceInfo.TYPE_WIRED_HEADPHONES,AudioDeviceInfo.TYPE_USB_HEADSET,AudioDeviceInfo.TYPE_BLE_HEADSET)}
        if(preferred==null){toast("请先连接立体声耳机");return}
        testingStereo=true
        worker.execute{
            var t:AudioTrack?=null
            var result="测试音已播放：先左耳，后右耳。请亲自确认；软件无法保证物理声道分离。"
            try{
                val min=AudioTrack.getMinBufferSize(24000,AudioFormat.CHANNEL_OUT_STEREO,AudioFormat.ENCODING_PCM_16BIT)
                val track=AudioTrack.Builder().setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setAllowedCapturePolicy(AudioAttributes.ALLOW_CAPTURE_BY_NONE).build())
                    .setAudioFormat(AudioFormat.Builder().setSampleRate(24000).setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                    .setBufferSizeInBytes(maxOf(min,9600)).setTransferMode(AudioTrack.MODE_STREAM).build()
                t=track;track.setPreferredDevice(preferred);track.play();track.write(ShortArray(9600),0,9600)
                for(channel in 0..1){
                    repeat(25){
                        val r=track.routedDevice
                        check(r!=null&&r.id==preferred.id&&(r.channelCounts.isEmpty()||r.channelCounts.any{it>=2}))
                        val pcm=ShortArray(960)
                        repeat(480){i->pcm[i*2+channel]=(sin(2*Math.PI*(if(channel==0)440 else 660)*i/24000)*2500).toInt().toShort()}
                        check(track.write(pcm,0,pcm.size)>0)
                    }
                    track.write(ShortArray(4800),0,4800)
                }
            }catch(_:Exception){result="耳机输出路由检查失败，测试已终止"}
            finally{try{t?.stop();t?.release()}catch(_:Exception){};handler.post{testingStereo=false;toast(result)}}
        }
    }
    private fun newCard(parent:LinearLayout)=LinearLayout(this).apply{
        orientation=LinearLayout.VERTICAL;setPadding(dp(18),dp(14),dp(18),dp(14));background=rounded(card,20)
        parent.addView(this,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(14)})
    }
    private fun rounded(color:Int,radius:Int)=GradientDrawable().apply{setColor(color);cornerRadius=dp(radius).toFloat()}
    private fun section(label:String){text(label,20f).apply{setTextColor(accent);typeface=Typeface.DEFAULT_BOLD}}
    private fun text(s:String,size:Float=15f)=TextView(this).apply{text=s;textSize=size;setTextColor(if(size>=18f)ink else muted);if(size>=20f)typeface=Typeface.DEFAULT_BOLD;setPadding(0,dp(9),0,dp(7));column.addView(this)}
    private fun button(label:String,primary:Boolean=false,action:()->Unit)=Button(this).apply{
        text=label;isAllCaps=false;textSize=if(primary)18f else 15f;minHeight=dp(if(primary)60 else 48)
        if(primary){background=rounded(accent,18);setTextColor(bg)}else{setTextColor(ink)}
        setOnClickListener{action()};column.addView(this,LinearLayout.LayoutParams(-1,-2).apply{topMargin=dp(6)})
    }
    private fun spinner(values:List<String>)=Spinner(this).apply{adapter=ArrayAdapter(this@MainActivity,android.R.layout.simple_spinner_dropdown_item,values);column.addView(this)}
    private fun slider(label:String,initial:Int=100,onChange:(Float)->Unit){
        val caption=text("$label · $initial%",15f)
        onChange(initial/100f)
        column.addView(SeekBar(this).apply{if(label=="我的译文"||label=="译文音量")gainASliders.add(this);max=100;progress=initial;progressTintList=ColorStateList.valueOf(accent);thumbTintList=ColorStateList.valueOf(accent);contentDescription=label;setOnSeekBarChangeListener(object:SeekBar.OnSeekBarChangeListener{
            override fun onProgressChanged(s:SeekBar?,p:Int,fromUser:Boolean){caption.text="$label · $p%";if(fromUser){onChange(p/100f);if(s!=null&&s in gainASliders)gainASliders.filter{it!==s}.forEach{it.progress=p}}}
            override fun onStartTrackingTouch(s:SeekBar?){}
            override fun onStopTrackingTouch(s:SeekBar?){}
        })})
    }
    @Deprecated("Back compatibility")
    override fun onBackPressed(){
        if(showingSettings&&!intro){if(validSettings()){saveSettings();showSettings(false)}}
        else if(showingSettings&&intro&&introPage==1){introPage=0;showSettings(true)}
        else super.onBackPressed()
    }
    private fun toast(s:String){Toast.makeText(this,s,Toast.LENGTH_LONG).show()}
    override fun onDestroy(){destroyed=true;handler.removeCallbacksAndMessages(null);probe?.stop();worker.shutdownNow();if(isFinishing&&TranslateService.running&&sourceMode.selectedItemPosition==0)stopServiceNow();super.onDestroy()}
}
