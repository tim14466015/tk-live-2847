package com.tim14466015.kaigong;
import android.Manifest;import android.app.*;import android.content.*;import android.content.pm.PackageManager;
import android.graphics.*;import android.hardware.camera2.*;import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.*;import android.opengl.*;import android.os.*;import android.util.Size;import android.view.*;import android.widget.*;
import java.io.*;import java.net.*;import java.nio.*;import java.util.*;import java.util.concurrent.*;
import javax.microedition.khronos.egl.*;import javax.microedition.khronos.opengles.*;
import javax.net.ssl.*;

public class MainActivity extends Activity{
 GLSurfaceView glView;TextView status;LinearLayout bar;Button liveBtn;
 CameraManager manager;HandlerThread thread;Handler handler;
 List<CameraDevice> devices=new ArrayList<>();List<CameraCaptureSession> sessions=new ArrayList<>();
 String ultraId="2",wideId="0",frontId="1",rearId="0";float zoom=1f;boolean pipOn=true,swapped=false;
 Renderer renderer;volatile boolean live=false;Rtmp rtmp;MediaCodec venc,aenc;AudioRecord mic;
 Thread vThread,aThread;long liveStart=0;volatile long bytesSent=0;Handler ui=new Handler(Looper.getMainLooper());
 SharedPreferences prefs;YouTubeAuth yt;String privacy="unlisted";Button loginBtn,visBtn;

 protected void onCreate(Bundle b){super.onCreate(b);prefs=getSharedPreferences("kaigong",MODE_PRIVATE);yt=new YouTubeAuth(prefs);privacy=prefs.getString("privacy","unlisted");
  FrameLayout root=new FrameLayout(this);root.setBackgroundColor(Color.BLACK);
  renderer=new Renderer();glView=new GLSurfaceView(this);glView.setEGLContextClientVersion(2);
  glView.setRenderer(renderer);glView.setRenderMode(GLSurfaceView.RENDERMODE_CONTINUOUSLY);
  root.addView(glView,new FrameLayout.LayoutParams(-1,-1));
  status=new TextView(this);status.setTextColor(Color.WHITE);status.setBackgroundColor(0x99000000);
  status.setTextSize(16);status.setPadding(20,12,20,12);status.setText("開工啦");
  root.addView(status,new FrameLayout.LayoutParams(-2,-2,Gravity.TOP|Gravity.START));
  bar=new LinearLayout(this);bar.setOrientation(LinearLayout.HORIZONTAL);bar.setGravity(Gravity.CENTER);
  bar.setBackgroundColor(0x99000000);bar.setPadding(8,8,8,8);
  addBtn("0.5x",v->{rearId=ultraId;zoom=1f;restart();});
  addBtn("1x",v->{rearId=wideId;zoom=1f;restart();});
  addBtn("1.5x",v->{rearId=wideId;zoom=1.5f;restart();});
  addBtn("2x",v->{rearId=wideId;zoom=2f;restart();});
  addBtn("3x",v->{rearId=wideId;zoom=3f;restart();});
  addBtn("小窗",v->{pipOn=!pipOn;restart();});
  addBtn("交換",v->{swapped=!swapped;restart();});
  loginBtn=addBtn(yt.loggedIn()?"已登入YouTube":"登入YouTube",v->{try{yt.login(this);}catch(Exception e){setStatus("登入失敗："+e.getMessage());}});
  addBtn("標題簡介",v->metaDialog());
  visBtn=addBtn(privacy.equals("public")?"公開":"不公開",v->{privacy=privacy.equals("public")?"unlisted":"public";prefs.edit().putString("privacy",privacy).apply();visBtn.setText(privacy.equals("public")?"公開":"不公開");});
  addBtn("金鑰(後備)",v->keyDialog());
  liveBtn=addBtn("開始直播",v->{if(live)stopLive();else startLive();});
  root.addView(bar,new FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM));
  setContentView(root);handleAuth(getIntent());manager=(CameraManager)getSystemService(CAMERA_SERVICE);detect();
  List<String> need=new ArrayList<>();
  if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED)need.add(Manifest.permission.CAMERA);
  if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED)need.add(Manifest.permission.RECORD_AUDIO);
  if(!need.isEmpty())requestPermissions(need.toArray(new String[0]),1);else startThread();
 }
 Button addBtn(String t,View.OnClickListener l){Button btn=new Button(this);btn.setText(t);btn.setTextSize(15);
  btn.setOnClickListener(l);LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(-2,-2);p.setMargins(4,0,4,0);
  bar.addView(btn,p);return btn;}
 protected void onNewIntent(Intent i){super.onNewIntent(i);setIntent(i);handleAuth(i);}
 void handleAuth(Intent i){if(i==null||i.getData()==null)return;
  new Thread(()->{try{if(yt.handleRedirect(i.getData())){setStatus("開工啦｜YouTube 登入成功");
   ui.post(()->loginBtn.setText("已登入YouTube"));}}catch(Exception e){setStatus("登入失敗："+e.getMessage());}}).start();}
 static final String DEF_TITLE="開工啦！香港街景的士直播 | Let's Go! Hong Kong Taxi Street View LIVE";
 static final String DEF_DESC="🚕 開工啦！跟住天然一齊坐的士遊香港！\n香港街景實時直播：大街小巷、霓虹燈、海港夜景，全部第一身視角。\n無論你係香港人懷緬家鄉，定係外國朋友想睇真實香港，歡迎入嚟一齊吹水！\n\n🚕 Let's go! Ride along with Tim Yin in a Hong Kong taxi!\nLive street view of Hong Kong in real time — busy streets, neon lights, harbour views, all from the driver's seat.\nWhether you're from Hong Kong missing home, or curious about the real Hong Kong, come join the ride and chat!\n\n📍 香港 Hong Kong\n🚖 大黃蜂的士 Bumblebee Taxi\n💬 歡迎留言講你想去邊區！Tell me where you'd like to go!\n\n#HongKong #香港 #的士 #Taxi #StreetView #街景 #直播 #Live #HongKongTaxi #POV";
 static final String DEF_TAGS="香港直播, 香港街景, 的士直播, 香港的士, 街景直播, 香港夜景, Hong Kong live, Hong Kong street view, Hong Kong taxi, taxi driver POV, Hong Kong streets, Hong Kong night, live stream Hong Kong, taxi live, Hong Kong tour, virtual tour Hong Kong";
 void metaDialog(){LinearLayout lay=new LinearLayout(this);lay.setOrientation(LinearLayout.VERTICAL);
  EditText t=new EditText(this);t.setHint("標題");t.setText(prefs.getString("yt_title",DEF_TITLE));lay.addView(t);
  EditText d=new EditText(this);d.setHint("簡介/內容");d.setMinLines(4);d.setText(prefs.getString("yt_desc",DEF_DESC));lay.addView(d);
  EditText g=new EditText(this);g.setHint("標籤（逗號分隔）");g.setText(prefs.getString("yt_tags",DEF_TAGS));lay.addView(g);
  ScrollView sv=new ScrollView(this);sv.addView(lay);
  new AlertDialog.Builder(this).setTitle("直播標題・簡介・標籤").setView(sv)
   .setPositiveButton("儲存",(x,w)->{prefs.edit().putString("yt_title",t.getText().toString())
    .putString("yt_desc",d.getText().toString()).putString("yt_tags",g.getText().toString()).apply();
    setStatus("開工啦｜標題簡介已儲存");}).setNegativeButton("取消",null).show();}
 public void onRequestPermissionsResult(int r,String[]p,int[]g){startThread();}
 void detect(){try{List<String[]> rear=new ArrayList<>();boolean frontSet=false;
  for(String id:manager.getCameraIdList()){CameraCharacteristics c=manager.getCameraCharacteristics(id);
   Integer f=c.get(CameraCharacteristics.LENS_FACING);float[] fl=c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS);
   float focal=(fl!=null&&fl.length>0)?fl[0]:99;
   if(f!=null&&f==CameraCharacteristics.LENS_FACING_FRONT&&!frontSet){frontId=id;frontSet=true;}
   if(f!=null&&f==CameraCharacteristics.LENS_FACING_BACK)rear.add(new String[]{id,String.valueOf(focal)});}
  rear.sort((a,b)->Float.compare(Float.parseFloat(a[1]),Float.parseFloat(b[1])));
  if(rear.size()>=2){ultraId=rear.get(0)[0];wideId=rear.get(rear.size()-1)[0];}
  else if(rear.size()==1){wideId=ultraId=rear.get(0)[0];}rearId=wideId;
 }catch(Exception e){}}
 void startThread(){if(thread==null){thread=new HandlerThread("cam");thread.start();handler=new Handler(thread.getLooper());}restart();}
 String lensLabel(){return rearId.equals(ultraId)?"0.5x 超廣角":(zoom==1f?"1x 廣角":zoom+"x");}
 void setStatus(String s){ui.post(()->status.setText(s));}
 synchronized void restart(){if(handler==null)return;
  for(CameraCaptureSession s:sessions)try{s.close();}catch(Exception e){}sessions.clear();
  for(CameraDevice d:devices)try{d.close();}catch(Exception e){}devices.clear();
  if(!live)setStatus("開工啦｜"+lensLabel()+(pipOn?"｜小窗開":"｜小窗關")+(swapped?"｜交換中":""));
  // wait for GL surface textures
  new Thread(()->{for(int i=0;i<50&&renderer.stMain==null;i++)try{Thread.sleep(100);}catch(Exception e){}
   if(renderer.stMain==null)return;
   String mainId=swapped?frontId:rearId;String pipId=swapped?rearId:frontId;
   open(renderer.stMain,mainId,swapped?1f:zoom);
   if(pipOn)open(renderer.stPip,pipId,swapped?zoom:1f);
  }).start();}
 Size choose(CameraCharacteristics c){StreamConfigurationMap m=c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
  Size[] sizes=m==null?null:m.getOutputSizes(SurfaceTexture.class);if(sizes==null||sizes.length==0)return new Size(1280,720);
  Size best=null;double bs=1e9;
  for(Size s:sizes){if(s.getWidth()>1920||s.getHeight()>1080)continue;
   double score=Math.abs((double)s.getWidth()/s.getHeight()-16.0/9)*1000+Math.abs(s.getWidth()-1280)/1000.0;
   if(score<bs){bs=score;best=s;}}return best!=null?best:sizes[0];}
 void open(SurfaceTexture st,String id,float z){try{
  if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED)return;
  CameraCharacteristics c=manager.getCameraCharacteristics(id);Size preview=choose(c);
  Rect active=c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE);
  st.setDefaultBufferSize(preview.getWidth(),preview.getHeight());Surface surf=new Surface(st);
  manager.openCamera(id,new CameraDevice.StateCallback(){
   public void onOpened(CameraDevice cam){devices.add(cam);try{
    cam.createCaptureSession(Collections.singletonList(surf),new CameraCaptureSession.StateCallback(){
     public void onConfigured(CameraCaptureSession ses){sessions.add(ses);try{
      CaptureRequest.Builder req=cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);req.addTarget(surf);
      req.set(CaptureRequest.CONTROL_AF_MODE,CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO);
      if(z>1f&&active!=null){int cw=(int)(active.width()/z),ch=(int)(active.height()/z);
       int l=active.left+(active.width()-cw)/2,t=active.top+(active.height()-ch)/2;
       req.set(CaptureRequest.SCALER_CROP_REGION,new Rect(l,t,l+cw,t+ch));}
      ses.setRepeatingRequest(req.build(),null,handler);
     }catch(Exception e){setStatus("預覽失敗："+e.getMessage());}}
     public void onConfigureFailed(CameraCaptureSession s){setStatus("鏡頭設定失敗 ID "+id);}
    },handler);}catch(Exception e){setStatus("出錯："+e.getMessage());}}
   public void onDisconnected(CameraDevice cam){cam.close();}
   public void onError(CameraDevice cam,int err){cam.close();setStatus("鏡頭開啟失敗 ID "+id+" 錯誤碼 "+err);}
  },handler);}catch(Exception e){setStatus("開鏡頭失敗："+e.getMessage());}}

 void keyDialog(){EditText et=new EditText(this);et.setHint("貼上 YouTube 串流金鑰");
  et.setInputType(0x00000081);et.setText(prefs.getString("ytkey",""));
  new AlertDialog.Builder(this).setTitle("YouTube 串流金鑰")
   .setMessage("YouTube Studio → 建立 → 直播 → 串流設定，複製「串流金鑰」貼喺度。金鑰只存喺呢部手機，唔好俾其他人。")
   .setView(et).setPositiveButton("儲存",(d,w)->{prefs.edit().putString("ytkey",et.getText().toString().trim()).apply();
    setStatus("開工啦｜金鑰已儲存");}).setNegativeButton("取消",null).show();}

 // ---------- Live ----------
 void startLive(){String key=prefs.getString("ytkey","");
  if(!yt.loggedIn()&&key.isEmpty()){try{yt.login(this);}catch(Exception e){}
   setStatus("開工啦｜請先登入 YouTube（或用金鑰後備）");return;}
  if(checkSelfPermission(Manifest.permission.RECORD_AUDIO)!=PackageManager.PERMISSION_GRANTED){
   requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},2);return;}
  live=true;bytesSent=0;liveStart=System.currentTimeMillis();
  ui.post(()->liveBtn.setText("停止直播"));setStatus("開工啦｜連接 YouTube 中…");
  new Thread(()->{try{
   String useKey=key;
   if(yt.loggedIn()){setStatus("開工啦｜建立 YouTube 直播中…");
    String[] ing=yt.createLive(prefs.getString("yt_title",DEF_TITLE),prefs.getString("yt_desc",DEF_DESC),
     prefs.getString("yt_tags",DEF_TAGS),privacy);useKey=ing[1];}
   rtmp=new Rtmp();rtmp.connect(useKey);
   setupEncoders();renderer.startEncode(venc.createInputSurface());
   venc.start();aenc.start();startMic();
   vThread=new Thread(this::videoLoop);vThread.start();
   aThread=new Thread(this::audioLoop);aThread.start();
   setStatus("開工啦｜🔴 直播中");
   while(live){Thread.sleep(1000);long sec=(System.currentTimeMillis()-liveStart)/1000;
    double mbps=sec>0?bytesSent*8.0/sec/1e6:0;
    setStatus(String.format(Locale.US,"開工啦｜🔴 直播中 %02d:%02d｜%.1f Mbps｜%s",sec/60,sec%60,mbps,lensLabel()));}
  }catch(Exception e){setStatus("直播失敗："+e.getMessage());stopLive();}}).start();}
 void setupEncoders()throws Exception{
  MediaFormat vf=MediaFormat.createVideoFormat("video/avc",1280,720);
  vf.setInteger(MediaFormat.KEY_COLOR_FORMAT,MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface);
  vf.setInteger(MediaFormat.KEY_BIT_RATE,4500000);vf.setInteger(MediaFormat.KEY_FRAME_RATE,30);
  vf.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL,2);
  venc=MediaCodec.createEncoderByType("video/avc");venc.configure(vf,null,null,MediaCodec.CONFIGURE_FLAG_ENCODE);
  MediaFormat af=MediaFormat.createAudioFormat("audio/mp4a-latm",44100,1);
  af.setInteger(MediaFormat.KEY_AAC_PROFILE,MediaCodecInfo.CodecProfileLevel.AACObjectLC);
  af.setInteger(MediaFormat.KEY_BIT_RATE,128000);af.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE,16384);
  aenc=MediaCodec.createEncoderByType("audio/mp4a-latm");aenc.configure(af,null,null,MediaCodec.CONFIGURE_FLAG_ENCODE);}
 void startMic(){int min=AudioRecord.getMinBufferSize(44100,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
  mic=new AudioRecord(MediaRecorder.AudioSource.MIC,44100,AudioFormat.CHANNEL_IN_MONO,
   AudioFormat.ENCODING_PCM_16BIT,Math.max(min,8192));mic.startRecording();}
 long tsUs(long pts){return Math.max(0,(pts-liveStart*1000));}
 void videoLoop(){MediaCodec.BufferInfo info=new MediaCodec.BufferInfo();byte[] sps=null,pps=null;
  while(live){int idx=venc.dequeueOutputBuffer(info,10000);if(idx<0)continue;
   ByteBuffer buf=venc.getOutputBuffer(idx);byte[] data=new byte[info.size];buf.position(info.offset);buf.get(data);
   venc.releaseOutputBuffer(idx,false);
   if((info.flags&MediaCodec.BUFFER_FLAG_CODEC_CONFIG)!=0){
    List<byte[]> nals=splitNal(data);for(byte[] n:nals){if(n.length>0&&(n[0]&0x1f)==7)sps=n;if(n.length>0&&(n[0]&0x1f)==8)pps=n;}
    if(sps!=null&&pps!=null)try{rtmp.sendVideo(avcSeq(sps,pps),0,true);}catch(Exception e){}
    continue;}
   if(info.size==0)continue;
   boolean key=(info.flags&MediaCodec.BUFFER_FLAG_KEY_FRAME)!=0;
   try{byte[] tag=avcTag(data,key);rtmp.sendVideo(tag,info.presentationTimeUs/1000,key);bytesSent+=tag.length;}
   catch(Exception e){setStatus("推流中斷："+e.getMessage());stopLive();return;}}}
 void audioLoop(){MediaCodec.BufferInfo info=new MediaCodec.BufferInfo();boolean seq=false;
  byte[] pcm=new byte[4096];
  while(live){int in=aenc.dequeueInputBuffer(10000);
   if(in>=0){ByteBuffer ib=aenc.getInputBuffer(in);int n=mic!=null?mic.read(pcm,0,pcm.length):0;
    if(n>0){ib.clear();ib.put(pcm,0,n);aenc.queueInputBuffer(in,0,n,System.nanoTime()/1000,0);}
    else aenc.queueInputBuffer(in,0,0,System.nanoTime()/1000,0);}
   int idx=aenc.dequeueOutputBuffer(info,0);if(idx<0)continue;
   ByteBuffer buf=aenc.getOutputBuffer(idx);byte[] data=new byte[info.size];buf.position(info.offset);buf.get(data);
   aenc.releaseOutputBuffer(idx,false);
   if((info.flags&MediaCodec.BUFFER_FLAG_CODEC_CONFIG)!=0)continue;
   try{if(!seq){rtmp.sendAudio(new byte[]{(byte)0xAF,0,0x12,0x08},0);seq=true;}
    byte[] tag=new byte[data.length+2];tag[0]=(byte)0xAF;tag[1]=1;System.arraycopy(data,0,tag,2,data.length);
    long t=Math.max(0,System.currentTimeMillis()-liveStart);
    rtmp.sendAudio(tag,t);bytesSent+=tag.length;
   }catch(Exception e){setStatus("音訊推流中斷");stopLive();return;}}}
 List<byte[]> splitNal(byte[] d){List<byte[]> out=new ArrayList<>();int i=0;
  while(i<d.length-3){int sc=(d[i]==0&&d[i+1]==0&&d[i+2]==1)?3:(i<d.length-4&&d[i]==0&&d[i+1]==0&&d[i+2]==0&&d[i+3]==1)?4:0;
   if(sc==0){i++;continue;}int start=i+sc,j=start;
   while(j<d.length-3&&!(d[j]==0&&d[j+1]==0&&(d[j+2]==1||(j<d.length-4&&d[j+2]==0&&d[j+3]==1))))j++;
   int end=(j>=d.length-3)?d.length:j;out.add(Arrays.copyOfRange(d,start,end));i=j;}
  if(out.isEmpty())out.add(d);return out;}
 byte[] avcSeq(byte[] sps,byte[] pps){ByteArrayOutputStream o=new ByteArrayOutputStream();
  o.write(0x17);o.write(0);o.write(0);o.write(0);o.write(0);
  o.write(1);o.write(sps[1]);o.write(sps[2]);o.write(sps[3]);o.write(0xFF);o.write(0xE1);
  o.write(sps.length>>8);o.write(sps.length);o.write(sps,0,sps.length);
  o.write(1);o.write(pps.length>>8);o.write(pps.length);o.write(pps,0,pps.length);return o.toByteArray();}
 byte[] avcTag(byte[] d,boolean key){ByteArrayOutputStream o=new ByteArrayOutputStream();
  o.write(key?0x17:0x27);o.write(1);o.write(0);o.write(0);o.write(0);
  for(byte[] n:splitNal(d)){if(n.length==0)continue;int t=n[0]&0x1f;if(t==7||t==8||t==9)continue;
   o.write(n.length>>24);o.write(n.length>>16);o.write(n.length>>8);o.write(n.length);o.write(n,0,n.length);}
  return o.toByteArray();}
 synchronized void stopLive(){if(!live&&rtmp==null)return;live=false;
  ui.post(()->liveBtn.setText("開始直播"));
  renderer.stopEncode();
  try{if(mic!=null){mic.stop();mic.release();mic=null;}}catch(Exception e){}
  try{if(venc!=null){venc.stop();venc.release();venc=null;}}catch(Exception e){}
  try{if(aenc!=null){aenc.stop();aenc.release();aenc=null;}}catch(Exception e){}
  try{if(rtmp!=null){rtmp.close();rtmp=null;}}catch(Exception e){}
  setStatus("開工啦｜直播已停止");new Thread(()->yt.stopLiveApi()).start();}
 protected void onDestroy(){stopLive();for(CameraDevice d:devices)d.close();
  if(thread!=null)thread.quitSafely();super.onDestroy();}

 // ---------- GL composite ----------
 class Renderer implements GLSurfaceView.Renderer{
  int prog,texMain,texPip;SurfaceTexture stMain,stPip;int viewW,viewH;
  float[] mMain=new float[16],mPip=new float[16];
  volatile Surface encSurface;android.opengl.EGLSurface encEgl;android.opengl.EGLDisplay eglD;android.opengl.EGLContext eglC;android.opengl.EGLConfig eglCfg;
  final String VS="attribute vec4 aPos;attribute vec2 aTex;uniform mat4 uTexM;varying vec2 vTex;"+
   "void main(){gl_Position=aPos;vTex=(uTexM*vec4(aTex,0.,1.)).xy;}";
  final String FS="#extension GL_OES_EGL_image_external : require\nprecision mediump float;"+
   "uniform samplerExternalOES uTex;varying vec2 vTex;void main(){gl_FragColor=texture2D(uTex,vTex);}";
  FloatBuffer quad,tex;
  Renderer(){quad=buf(new float[]{-1,-1,1,-1,-1,1,1,1});tex=buf(new float[]{0,0,1,0,0,1,1,1});}
  FloatBuffer buf(float[] a){ByteBuffer b=ByteBuffer.allocateDirect(a.length*4);b.order(ByteOrder.nativeOrder());
   FloatBuffer f=b.asFloatBuffer();f.put(a);f.position(0);return f;}
  int shader(int t,String s){int id=GLES20.glCreateShader(t);GLES20.glShaderSource(id,s);GLES20.glCompileShader(id);return id;}
  int makeTex(){int[] t=new int[1];GLES20.glGenTextures(1,t,0);
   GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES,t[0]);
   GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES,GLES20.GL_TEXTURE_MIN_FILTER,GLES20.GL_LINEAR);
   GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES,GLES20.GL_TEXTURE_MAG_FILTER,GLES20.GL_LINEAR);
   GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES,GLES20.GL_TEXTURE_WRAP_S,GLES20.GL_CLAMP_TO_EDGE);
   GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES,GLES20.GL_TEXTURE_WRAP_T,GLES20.GL_CLAMP_TO_EDGE);
   return t[0];}
  public void onSurfaceCreated(GL10 gl,javax.microedition.khronos.egl.EGLConfig c){
   prog=GLES20.glCreateProgram();GLES20.glAttachShader(prog,shader(GLES20.GL_VERTEX_SHADER,VS));
   GLES20.glAttachShader(prog,shader(GLES20.GL_FRAGMENT_SHADER,FS));GLES20.glLinkProgram(prog);
   texMain=makeTex();texPip=makeTex();stMain=new SurfaceTexture(texMain);stPip=new SurfaceTexture(texPip);
   restart();}
  public void onSurfaceChanged(GL10 gl,int w,int h){viewW=w;viewH=h;}
  void drawTex(int texId,float[] m,int x,int y,int w,int h,boolean mirror){
   GLES20.glViewport(x,y,w,h);GLES20.glUseProgram(prog);
   int aPos=GLES20.glGetAttribLocation(prog,"aPos"),aTex=GLES20.glGetAttribLocation(prog,"aTex");
   int uM=GLES20.glGetUniformLocation(prog,"uTexM"),uT=GLES20.glGetUniformLocation(prog,"uTex");
   // aspect fill crop 16:9 source into viewport
   float va=(float)w/h,sa=16f/9;float sx=1,sy=1;
   if(va>sa)sy=sa/va;else sx=va/sa;
   float[] crop=new float[16];android.opengl.Matrix.setIdentityM(crop,0);
   android.opengl.Matrix.translateM(crop,0,0.5f,0.5f,0);android.opengl.Matrix.scaleM(crop,0,mirror?-sx:sx,sy,1);
   android.opengl.Matrix.translateM(crop,0,-0.5f,-0.5f,0);
   float[] fin=new float[16];android.opengl.Matrix.multiplyMM(fin,0,m,0,crop,0);
   GLES20.glUniformMatrix4fv(uM,1,false,fin,0);
   GLES20.glActiveTexture(GLES20.GL_TEXTURE0);GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES,texId);
   GLES20.glUniform1i(uT,0);
   GLES20.glEnableVertexAttribArray(aPos);GLES20.glVertexAttribPointer(aPos,2,GLES20.GL_FLOAT,false,0,quad);
   GLES20.glEnableVertexAttribArray(aTex);GLES20.glVertexAttribPointer(aTex,2,GLES20.GL_FLOAT,false,0,tex);
   GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP,0,4);
   GLES20.glDisableVertexAttribArray(aPos);GLES20.glDisableVertexAttribArray(aTex);}
  void drawScene(int w,int h){
   GLES20.glClearColor(0,0,0,1);GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT);
   drawTex(texMain,mMain,0,0,w,h,swapped);
   if(pipOn){int pw=w/4,ph=pw*9/16;drawTex(texPip,mPip,w-pw-16,h-ph-16,pw,ph,!swapped);}}
  public void onDrawFrame(GL10 gl){
   try{stMain.updateTexImage();stMain.getTransformMatrix(mMain);}catch(Exception e){}
   try{stPip.updateTexImage();stPip.getTransformMatrix(mPip);}catch(Exception e){}
   drawScene(viewW,viewH);
   if(encSurface!=null){try{
    if(encEgl==null){eglD=EGL14.eglGetCurrentDisplay();eglC=EGL14.eglGetCurrentContext();
     int[] cfgAtt={EGL14.EGL_RED_SIZE,8,EGL14.EGL_GREEN_SIZE,8,EGL14.EGL_BLUE_SIZE,8,EGL14.EGL_ALPHA_SIZE,8,
      EGL14.EGL_RENDERABLE_TYPE,EGL14.EGL_OPENGL_ES2_BIT,EGL14.EGL_SURFACE_TYPE,EGL14.EGL_WINDOW_BIT,EGL14.EGL_NONE};
     android.opengl.EGLConfig[] cfgs=new android.opengl.EGLConfig[1];int[] num=new int[1];
     EGL14.eglChooseConfig(eglD,cfgAtt,0,cfgs,0,1,num,0);eglCfg=cfgs[0];
     int[] surfAtt={EGL14.EGL_NONE};
     encEgl=EGL14.eglCreateWindowSurface(eglD,eglCfg,encSurface,surfAtt,0);}
    android.opengl.EGLSurface prev=EGL14.eglGetCurrentSurface(EGL14.EGL_DRAW);
    EGL14.eglMakeCurrent(eglD,encEgl,encEgl,eglC);
    drawScene(1280,720);
    EGLExt.eglPresentationTimeANDROID(eglD,encEgl,System.nanoTime());
    EGL14.eglSwapBuffers(eglD,encEgl);
    EGL14.eglMakeCurrent(eglD,prev,prev,eglC);
   }catch(Exception e){}}}
  void startEncode(Surface s){encSurface=s;}
  void stopEncode(){encSurface=null;
   glView.queueEvent(()->{if(encEgl!=null&&eglD!=null){EGL14.eglDestroySurface(eglD,encEgl);encEgl=null;}});}
 }

 // ---------- Minimal RTMP ----------
 static class Rtmp{
  Socket sock;InputStream in;OutputStream out;int chunk=4096;long invoke=2;
  void connect(String key)throws Exception{
   Exception last=null;
   for(String[] ep:new String[][]{{"a.rtmps.youtube.com","443","tls"},{"a.rtmp.youtube.com","1935","plain"}}){
    try{connectEp(ep[0],Integer.parseInt(ep[1]),ep[2].equals("tls"),key);return;}
    catch(Exception e){last=e;try{if(sock!=null)sock.close();}catch(Exception x){}}}
   throw last!=null?last:new IOException("連接失敗");}
  void connectEp(String host,int port,boolean tls,String key)throws Exception{
   sock=tls?SSLSocketFactory.getDefault().createSocket():new Socket();
   sock.connect(new InetSocketAddress(host,port),10000);sock.setSoTimeout(10000);
   in=sock.getInputStream();out=sock.getOutputStream();
   byte[] c1=new byte[1536];new Random().nextBytes(c1);
   long t=System.currentTimeMillis()/1000;
   c1[0]=(byte)(t>>24);c1[1]=(byte)(t>>16);c1[2]=(byte)(t>>8);c1[3]=(byte)t;
   c1[4]=0;c1[5]=0;c1[6]=0;c1[7]=0;
   out.write(3);out.write(c1);out.flush();
   int s0=in.read();byte[] s1=readN(1536);byte[] s2=readN(1536);
   if(s0!=3)throw new IOException("RTMP 握手失敗");
   out.write(s1);out.flush();
   sendMsg(3,20,0,amfCmd("connect",1,obj("app","live2","type","nonprivate",
    "tcUrl",(tls?"rtmps://":"rtmp://")+host+"/live2","flashVer","FMLE/3.0")));
   waitFor("_result",8000);
   sendMsg(3,20,0,amfCmd("releaseStream",0,null,key));
   sendMsg(3,20,0,amfCmd("FCPublish",0,null,key));
   sendMsg(3,20,0,amfCmd("createStream",invoke++,null));
   waitFor("_result",8000);
   sendMsg(3,20,0,amfPublish(key));
   waitFor("NetStream.Publish.Start",8000);
   sendMsg(3,18,0,metadata());
   sock.setSoTimeout(0);}
  byte[] readN(int n)throws Exception{byte[] b=new byte[n];int o=0;
   while(o<n){int r=in.read(b,o,n-o);if(r<0)throw new EOFException();o+=r;}return b;}
  void waitFor(String needle,long ms)throws Exception{long end=System.currentTimeMillis()+ms;
   ByteArrayOutputStream acc=new ByteArrayOutputStream();byte[] buf=new byte[4096];
   sock.setSoTimeout(2000);
   while(System.currentTimeMillis()<end){try{int r=in.read(buf);if(r<0)break;acc.write(buf,0,r);
    if(new String(acc.toByteArray(),"ISO-8859-1").contains(needle))return;
    if(new String(acc.toByteArray(),"ISO-8859-1").contains("_error"))throw new IOException("YouTube 拒絕連接，請檢查串流金鑰");
   }catch(SocketTimeoutException e){}}
   // publish start may not arrive on some servers; only hard-fail on connect
   if(needle.equals("_result"))throw new IOException("YouTube 無回應，請檢查網絡/金鑰");}
  synchronized void sendMsg(int csid,int type,long ts,byte[] payload)throws Exception{
   int off=0;boolean first=true;
   while(off<payload.length||first){int n=Math.min(chunk,payload.length-off);
    if(first){out.write(csid&0x3f);
     out.write((int)(ts>>16)&0xff);out.write((int)(ts>>8)&0xff);out.write((int)ts&0xff);
     out.write(payload.length>>16);out.write(payload.length>>8);out.write(payload.length);
     out.write(type);out.write(1);out.write(0);out.write(0);out.write(0);first=false;}
    else out.write(0xC0|(csid&0x3f));
    out.write(payload,off,n);off+=n;if(n==0)break;}
   out.flush();}
  void sendVideo(byte[] tag,long ts,boolean key)throws Exception{sendMsg(6,9,ts,tag);}
  void sendAudio(byte[] tag,long ts)throws Exception{sendMsg(7,8,ts,tag);}
  void close(){try{if(sock!=null)sock.close();}catch(Exception e){}}
  // AMF0 helpers
  static byte[] amfStr(String s)throws Exception{byte[] b=s.getBytes("UTF-8");
   ByteArrayOutputStream o=new ByteArrayOutputStream();o.write(2);o.write(b.length>>8);o.write(b.length);
   o.write(b);return o.toByteArray();}
  static byte[] amfNum(double d){ByteBuffer b=ByteBuffer.allocate(9);b.put((byte)0);b.putDouble(d);return b.array();}
  static byte[] obj(Object... kv)throws Exception{ByteArrayOutputStream o=new ByteArrayOutputStream();o.write(3);
   for(int i=0;i<kv.length;i+=2){byte[] k=String.valueOf(kv[i]).getBytes("UTF-8");
    o.write(k.length>>8);o.write(k.length);o.write(k);o.write(amfStr(String.valueOf(kv[i+1])));}
   o.write(0);o.write(0);o.write(9);return o.toByteArray();}
  static byte[] amfCmd(String name,double txn,byte[] arg,String... extra)throws Exception{
   ByteArrayOutputStream o=new ByteArrayOutputStream();o.write(amfStr(name));o.write(amfNum(txn));
   o.write(arg!=null?arg:new byte[]{5});
   for(String e:extra)o.write(amfStr(e));return o.toByteArray();}
  static byte[] amfPublish(String key)throws Exception{ByteArrayOutputStream o=new ByteArrayOutputStream();
   o.write(amfStr("publish"));o.write(amfNum(0));o.write(5);o.write(amfStr(key));o.write(amfStr("live"));
   return o.toByteArray();}
  static byte[] metadata()throws Exception{ByteArrayOutputStream o=new ByteArrayOutputStream();
   o.write(amfStr("@setDataFrame"));o.write(amfStr("onMetaData"));
   o.write(8);o.write(0);o.write(0);o.write(0);o.write(6);
   Object[][] kv={{"width",1280.0},{"height",720.0},{"videocodecid",7.0},{"audiocodecid",10.0},
    {"framerate",30.0},{"videodatarate",4500.0}};
   for(Object[] p:kv){byte[] k=((String)p[0]).getBytes("UTF-8");o.write(k.length>>8);o.write(k.length);
    o.write(k);o.write(amfNum((Double)p[1]));}
   o.write(0);o.write(0);o.write(9);return o.toByteArray();}
 }
}
