package com.tim14466015.kaigong;
import android.app.Activity;import android.content.*;import android.net.Uri;import android.util.Base64;
import java.io.*;import java.net.*;import java.nio.charset.StandardCharsets;import java.security.*;import java.util.*;
import java.util.regex.*;
/** Google OAuth (PKCE, custom-scheme redirect) + YouTube Live API. No Live King code. */
public class YouTubeAuth{
 static final String DEFAULT_CLIENT_ID="161603061103-n80fsgf23aop97kottr07r0mkompm0rm.apps.googleusercontent.com";
 static final String REDIRECT="com.tim14466015.kaigong:/oauth2redirect";
 static final String SCOPE="https://www.googleapis.com/auth/youtube";
 final SharedPreferences prefs;String broadcastId;
 YouTubeAuth(SharedPreferences p){prefs=p;}
 String clientId(){String c=prefs.getString("oauth_client_id","");return c.isEmpty()?DEFAULT_CLIENT_ID:c;}
 boolean loggedIn(){return !prefs.getString("yt_refresh","").isEmpty()||!prefs.getString("yt_access","").isEmpty();}
 void login(Activity a){
  try{byte[] v=new byte[32];new SecureRandom().nextBytes(v);
   String verifier=Base64.encodeToString(v,Base64.URL_SAFE|Base64.NO_WRAP|Base64.NO_PADDING);
   byte[] d=MessageDigest.getInstance("SHA-256").digest(verifier.getBytes(StandardCharsets.US_ASCII));
   String challenge=Base64.encodeToString(d,Base64.URL_SAFE|Base64.NO_WRAP|Base64.NO_PADDING);
   prefs.edit().putString("pkce_verifier",verifier).apply();
   String url="https://accounts.google.com/o/oauth2/v2/auth?client_id="+enc(clientId())
    +"&redirect_uri="+enc(REDIRECT)+"&response_type=code&scope="+enc(SCOPE)
    +"&code_challenge="+challenge+"&code_challenge_method=S256&access_type=offline&prompt=consent";
   a.startActivity(new Intent(Intent.ACTION_VIEW,Uri.parse(url)));
  }catch(Exception e){throw new RuntimeException(e);}}
 boolean handleRedirect(Uri uri)throws Exception{
  if(uri==null||uri.getQueryParameter("code")==null)return false;
  String body="code="+enc(uri.getQueryParameter("code"))+"&client_id="+enc(clientId())
   +"&redirect_uri="+enc(REDIRECT)+"&grant_type=authorization_code&code_verifier="+enc(prefs.getString("pkce_verifier",""));
  String r=http("POST","https://oauth2.googleapis.com/token",body,null);
  saveTokens(r);return true;}
 void saveTokens(String r){
  String at=json(r,"access_token"),rt=json(r,"refresh_token");
  SharedPreferences.Editor e=prefs.edit();
  if(at!=null)e.putString("yt_access",at);
  if(rt!=null)e.putString("yt_refresh",rt);
  e.putLong("yt_exp",System.currentTimeMillis()+3500_000L);e.apply();}
 String accessToken()throws Exception{
  if(System.currentTimeMillis()<prefs.getLong("yt_exp",0)&&!prefs.getString("yt_access","").isEmpty())
   return prefs.getString("yt_access","");
  String rt=prefs.getString("yt_refresh","");
  if(rt.isEmpty())throw new IOException("未登入 YouTube，請先撳「登入YouTube」");
  String r=http("POST","https://oauth2.googleapis.com/token",
   "client_id="+enc(clientId())+"&grant_type=refresh_token&refresh_token="+enc(rt),null);
  saveTokens(r);return prefs.getString("yt_access","");}
 /** Creates broadcast+stream, binds, returns {ingestionAddress, streamName}. */
 String[] createLive(String title,String desc,String tags,String privacy)throws Exception{
  String tok=accessToken();
  String now=new java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'",Locale.US).format(new Date());
  String bc="{\"snippet\":{\"title\":"+q(title)+",\"description\":"+q(desc)+",\"scheduledStartTime\":\""+now+"\"},"
   +"\"status\":{\"privacyStatus\":\""+privacy+"\",\"selfDeclaredMadeForKids\":false},"
   +"\"contentDetails\":{\"enableAutoStart\":true,\"enableAutoStop\":true}}";
  String r1=http("POST","https://www.googleapis.com/youtube/v3/liveBroadcasts?part=snippet,status,contentDetails",bc,tok);
  broadcastId=json(r1,"id");if(broadcastId==null)throw new IOException("建立直播失敗："+trim(r1));
  String st="{\"snippet\":{\"title\":"+q(title)+"},\"cdn\":{\"frameRate\":\"30fps\",\"ingestionType\":\"rtmp\",\"resolution\":\"720p\"}}";
  String r2=http("POST","https://www.googleapis.com/youtube/v3/liveStreams?part=snippet,cdn",st,tok);
  String streamId=json(r2,"id"),addr=json(r2,"ingestionAddress"),name=json(r2,"streamName");
  if(streamId==null||addr==null||name==null)throw new IOException("建立串流失敗："+trim(r2));
  http("POST","https://www.googleapis.com/youtube/v3/liveBroadcasts/bind?id="+enc(broadcastId)
   +"&part=id,contentDetails&streamId="+enc(streamId),null,tok);
  try{StringBuilder tg=new StringBuilder();
   for(String t:tags.split(",")){t=t.trim();if(!t.isEmpty()){if(tg.length()>0)tg.append(",");tg.append(q(t));}}
   String vu="{\"id\":"+q(broadcastId)+",\"snippet\":{\"title\":"+q(title)+",\"description\":"+q(desc)
    +",\"tags\":["+tg+"],\"categoryId\":\"22\"}}";
   http("PUT","https://www.googleapis.com/youtube/v3/videos?part=snippet",vu,tok);}catch(Exception e){}
  return new String[]{addr,name};}
 void stopLiveApi(){try{if(broadcastId!=null)
   http("POST","https://www.googleapis.com/youtube/v3/liveBroadcasts/transition?broadcastStatus=complete&id="
    +enc(broadcastId)+"&part=id,status",null,accessToken());}catch(Exception e){}}
 static String http(String method,String url,String body,String tok)throws Exception{
  HttpURLConnection c=(HttpURLConnection)new URL(url).openConnection();
  c.setRequestMethod(method);c.setConnectTimeout(15000);c.setReadTimeout(15000);
  if(tok!=null)c.setRequestProperty("Authorization","Bearer "+tok);
  if(body!=null){c.setDoOutput(true);
   c.setRequestProperty("Content-Type",url.contains("oauth2")?"application/x-www-form-urlencoded":"application/json");
   try(OutputStream o=c.getOutputStream()){o.write(body.getBytes(StandardCharsets.UTF_8));}}
  int code=c.getResponseCode();
  InputStream in=code>=400?c.getErrorStream():c.getInputStream();
  String r=in==null?"":new String(readAll(in),StandardCharsets.UTF_8);
  if(code>=400)throw new IOException("YouTube API "+code+"："+trim(r));
  return r;}
 static byte[] readAll(InputStream in)throws Exception{ByteArrayOutputStream o=new ByteArrayOutputStream();
  byte[] b=new byte[4096];int n;while((n=in.read(b))>0)o.write(b,0,n);return o.toByteArray();}
 static String json(String s,String key){Matcher m=Pattern.compile("\""+key+"\"\\s*:\\s*\"([^\"]+)\"").matcher(s);
  return m.find()?m.group(1).replace("\\/","/"):null;}
 static String q(String s){return "\""+s.replace("\\","\\\\").replace("\"","\\\"")+"\"";}
 static String enc(String s)throws Exception{return URLEncoder.encode(s,"UTF-8");}
 static String trim(String s){return s.length()>220?s.substring(0,220):s;}
}
