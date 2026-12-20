package com.tim14466015.kaigong;
import android.Manifest;import android.app.Activity;import android.content.pm.PackageManager;
import android.graphics.*;import android.hardware.camera2.*;import android.hardware.camera2.params.StreamConfigurationMap;
import android.os.*;import android.util.Size;import android.view.*;import android.widget.*;
import java.util.*;
public class MainActivity extends Activity{
 TextureView mainView,pipView;TextView status;LinearLayout bar;
 CameraManager manager;HandlerThread thread;Handler handler;
 List<CameraDevice> devices=new ArrayList<>();List<CameraCaptureSession> sessions=new ArrayList<>();
 String ultraId="2",wideId="0",frontId="1",rearId="0";float zoom=1f;boolean pipOn=true,swapped=false;
 Map<String,Button> btns=new HashMap<>();
 protected void onCreate(Bundle b){super.onCreate(b);
  FrameLayout root=new FrameLayout(this);root.setBackgroundColor(Color.BLACK);
  mainView=new TextureView(this);root.addView(mainView,new FrameLayout.LayoutParams(-1,-1));
  pipView=new TextureView(this);
  FrameLayout.LayoutParams pp=new FrameLayout.LayoutParams(512,288,Gravity.TOP|Gravity.END);pp.setMargins(0,24,24,0);
  root.addView(pipView,pp);
  status=new TextView(this);status.setTextColor(Color.WHITE);status.setBackgroundColor(0x99000000);
  status.setTextSize(16);status.setPadding(20,12,20,12);status.setText("開工啦士播");
  root.addView(status,new FrameLayout.LayoutParams(-2,-2,Gravity.TOP|Gravity.START));
  bar=new LinearLayout(this);bar.setOrientation(LinearLayout.HORIZONTAL);bar.setGravity(Gravity.CENTER);
  bar.setBackgroundColor(0x99000000);bar.setPadding(12,12,12,12);
  addBtn("0.5x 超廣角",v->{rearId=ultraId;zoom=1f;restart();});
  addBtn("1x 廣角",v->{rearId=wideId;zoom=1f;restart();});
  addBtn("1.5x",v->{rearId=wideId;zoom=1.5f;restart();});
  addBtn("2x",v->{rearId=wideId;zoom=2f;restart();});
  addBtn("3x",v->{rearId=wideId;zoom=3f;restart();});
  addBtn("前鏡小窗",v->{pipOn=!pipOn;pipView.setVisibility(pipOn?View.VISIBLE:View.GONE);restart();});
  addBtn("交換主/小窗",v->{swapped=!swapped;restart();});
  root.addView(bar,new FrameLayout.LayoutParams(-1,-2,Gravity.BOTTOM));
  setContentView(root);manager=(CameraManager)getSystemService(CAMERA_SERVICE);
  detect();
  if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED)
   requestPermissions(new String[]{Manifest.permission.CAMERA},1);else startThreadAndOpen();
 }
 void addBtn(String t,View.OnClickListener l){Button btn=new Button(this);btn.setText(t);btn.setTextSize(16);
  btn.setOnClickListener(l);LinearLayout.LayoutParams p=new LinearLayout.LayoutParams(-2,-2);p.setMargins(6,0,6,0);
  bar.addView(btn,p);btns.put(t,btn);}
 public void onRequestPermissionsResult(int r,String[]p,int[]g){
  if(g.length>0&&g[0]==PackageManager.PERMISSION_GRANTED)startThreadAndOpen();
  else status.setText("未批相機權限，請去設定開啟");}
 void detect(){try{List<String[]> rear=new ArrayList<>();
  for(String id:manager.getCameraIdList()){CameraCharacteristics c=manager.getCameraCharacteristics(id);
   Integer f=c.get(CameraCharacteristics.LENS_FACING);float[] fl=c.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS);
   float focal=(fl!=null&&fl.length>0)?fl[0]:99;
   if(f!=null&&f==CameraCharacteristics.LENS_FACING_FRONT&&frontId.equals("1"))frontId=id;
   if(f!=null&&f==CameraCharacteristics.LENS_FACING_BACK)rear.add(new String[]{id,String.valueOf(focal)});}
  rear.sort((a,b)->Float.compare(Float.parseFloat(a[1]),Float.parseFloat(b[1])));
  if(rear.size()>=2){ultraId=rear.get(0)[0];wideId=rear.get(rear.size()-1)[0];}
  else if(rear.size()==1){wideId=ultraId=rear.get(0)[0];}
  rearId=wideId;
 }catch(Exception e){}}
 void startThreadAndOpen(){if(thread==null){thread=new HandlerThread("cam");thread.start();handler=new Handler(thread.getLooper());}restart();}
 synchronized void restart(){for(CameraCaptureSession s:sessions)try{s.close();}catch(Exception e){}
  sessions.clear();for(CameraDevice d:devices)try{d.close();}catch(Exception e){}devices.clear();
  String mainId=swapped?frontId:rearId;String pipId=swapped?rearId:frontId;
  float mainZoom=swapped?1f:zoom;float pipZoom=swapped?zoom:1f;
  String lens=rearId.equals(ultraId)?"0.5x 超廣角":(zoom==1f?"1x 廣角":zoom+"x");
  status.setText("開工啦士播｜"+lens+(pipOn?"｜前鏡小窗開":"｜小窗關")+(swapped?"｜交換中":""));
  openWhenReady(mainView,mainId,swapped,mainZoom);
  if(pipOn)openWhenReady(pipView,pipId,!swapped,pipZoom);}
 void openWhenReady(TextureView v,String id,boolean isFront,float z){
  v.setSurfaceTextureListener(new TextureView.SurfaceTextureListener(){
   public void onSurfaceTextureAvailable(SurfaceTexture s,int w,int h){open(v,id,isFront,z);}
   public void onSurfaceTextureSizeChanged(SurfaceTexture s,int w,int h){}
   public boolean onSurfaceTextureDestroyed(SurfaceTexture s){return true;}
   public void onSurfaceTextureUpdated(SurfaceTexture s){}});
  if(v.isAvailable())open(v,id,isFront,z);}
 Size choose(CameraCharacteristics c,TextureView v){StreamConfigurationMap m=c.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
  Size[] sizes=m==null?null:m.getOutputSizes(SurfaceTexture.class);if(sizes==null||sizes.length==0)return new Size(1280,720);
  double target=16.0/9;Size best=null;double bs=1e9;
  for(Size s:sizes){if(s.getWidth()>1920||s.getHeight()>1080)continue;
   double score=Math.abs((double)s.getWidth()/s.getHeight()-target)*1000+Math.abs(s.getWidth()-1280)/1000.0;
   if(score<bs){bs=score;best=s;}}return best!=null?best:sizes[0];}
 void transform(TextureView v,Size p,boolean isFront){int vw=v.getWidth(),vh=v.getHeight();if(vw==0||vh==0)return;
  int rot=getWindowManager().getDefaultDisplay().getRotation();Matrix mx=new Matrix();
  RectF vr=new RectF(0,0,vw,vh);float cx=vr.centerX(),cy=vr.centerY();
  if(rot==Surface.ROTATION_90||rot==Surface.ROTATION_270){
   RectF br=new RectF(0,0,p.getHeight(),p.getWidth());br.offset(cx-br.centerX(),cy-br.centerY());
   mx.setRectToRect(vr,br,Matrix.ScaleToFit.FILL);
   float sc=Math.max((float)vh/p.getHeight(),(float)vw/p.getWidth());mx.postScale(sc,sc,cx,cy);
   mx.postRotate(90*(rot-2),cx,cy);}
  else if(rot==Surface.ROTATION_180)mx.postRotate(180,cx,cy);
  if(isFront)mx.postScale(-1,1,cx,cy);
  runOnUiThread(()->v.setTransform(mx));}
 void open(TextureView v,String id,boolean isFront,float z){try{
  if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED)return;
  CameraCharacteristics c=manager.getCameraCharacteristics(id);Size preview=choose(c,v);
  Rect active=c.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE);
  manager.openCamera(id,new CameraDevice.StateCallback(){
   public void onOpened(CameraDevice cam){devices.add(cam);try{
    SurfaceTexture st=v.getSurfaceTexture();st.setDefaultBufferSize(preview.getWidth(),preview.getHeight());
    transform(v,preview,isFront);Surface surf=new Surface(st);
    cam.createCaptureSession(Collections.singletonList(surf),new CameraCaptureSession.StateCallback(){
     public void onConfigured(CameraCaptureSession ses){sessions.add(ses);try{
      CaptureRequest.Builder req=cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);req.addTarget(surf);
      if(z>1f&&active!=null){int cw=(int)(active.width()/z),ch=(int)(active.height()/z);
       int l=active.left+(active.width()-cw)/2,t=active.top+(active.height()-ch)/2;
       req.set(CaptureRequest.SCALER_CROP_REGION,new Rect(l,t,l+cw,t+ch));}
      ses.setRepeatingRequest(req.build(),null,handler);
     }catch(Exception e){runOnUiThread(()->status.setText("預覽失敗："+e.getMessage()));}}
     public void onConfigureFailed(CameraCaptureSession s){runOnUiThread(()->status.setText("鏡頭設定失敗 ID "+id));}
    },handler);}catch(Exception e){runOnUiThread(()->status.setText("出錯："+e.getMessage()));}}
   public void onDisconnected(CameraDevice cam){cam.close();}
   public void onError(CameraDevice cam,int err){cam.close();
    runOnUiThread(()->status.setText("鏡頭開啟失敗 ID "+id+" 錯誤碼 "+err));}
  },handler);}catch(Exception e){status.setText("開鏡頭失敗："+e.getMessage());}}
 protected void onDestroy(){for(CameraDevice d:devices)d.close();if(thread!=null)thread.quitSafely();super.onDestroy();}
}
