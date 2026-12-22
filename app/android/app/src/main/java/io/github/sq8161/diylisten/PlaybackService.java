// 文件名：PlaybackService.java。功能：维护本地队列、媒体会话和音频焦点。用途：熄屏或退出播放页后仍可通过通知及耳机控制。
package io.github.sq8161.diylisten;

import android.app.*;
import android.content.*;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.*;
import android.media.session.*;
import android.os.*;
import java.io.File;
import java.util.*;

public class PlaybackService extends Service {
    private static final String CHANNEL="player";
    private static final int NOTICE=23;
    private static PlaybackService active;
    private static List<Map<String,Object>> queue=Collections.emptyList();
    private static int index;
    private static String error;
    private static File root;
    private MediaSession session;
    private MediaPlayer player;
    private AudioManager audio;
    private AudioFocusRequest focus;
    private boolean ready, wanted, resume, foreground;
    private Bitmap cover;
    private final AudioAttributes attributes=new AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build();

    private static boolean visible;
    private final Handler clock=new Handler(Looper.getMainLooper());
    private final Runnable advance=this::tickLyrics;
    private BackgroundLyrics overlay;
    private TreeMap<Long,String> captions=new TreeMap<>();
    private String currentLine="";

    // 由Activity可见性驱动，无需后台Flutter定时器。返回前台立即移除浮层。
    static void visibility(boolean shown){
        visible=shown;
        if(active!=null) active.tickLyrics();
    }

    // 同步当前队列的歌词偏移，循环播放和后台切回该曲时仍然有效。
    static void adjust(int id,int delay){
        for(Map<String,Object> item:queue){
            if(((Number)item.get("id")).intValue()==id) item.put("delay",delay);
        }
        if(active!=null) active.tickLyrics();
    }

    // 从真实进度定位当前行，暂停、切歌或回到前台时恢复原媒体信息，仅换行时重发通知。
    private void tickLyrics(){
        clock.removeCallbacks(advance);
        boolean running=active==this && ready && wanted && !visible && !queue.isEmpty() && !captions.isEmpty();
        String line="";
        if(running){
            long position=player.getCurrentPosition()-((Number)queue.get(index).get("delay")).longValue();
            Map.Entry<Long,String> row=captions.floorEntry(position);
            if(row!=null) line=row.getValue();
            Long next=captions.higherKey(position);
            clock.postDelayed(advance,next==null?1000:Math.max(30,Math.min(1000,next-position)));
        }
        overlay.display(line,running && getSharedPreferences("lyrics",0).getBoolean("overlay",false));
        if(!line.equals(currentLine)){
            currentLine=line;
            update(true);
        }
    }

    // 队列只在同一进程主线程交换，避免数千首歌曲进入Binder而超过系统消息限制。
    static void start(Context context,File folder,List<Map<String,Object>> tracks,int at) {
        if(folder==null || tracks==null || at<0 || at>=tracks.size()) throw new IllegalArgumentException("播放列表已失效");
        Intent launch=new Intent(context,PlaybackService.class).setAction("open");
        if(Build.VERSION.SDK_INT>=26) context.startForegroundService(launch);
        else context.startService(launch);
        root=folder;
        queue=tracks;
        index=at;
        error=null;
    }

    // 切换曲库必须先释放旧文件，避免队列编号在新项目中指向其他歌曲。
    static void stopCurrent(){
        if(active!=null) active.finishPlayback();
        queue=Collections.emptyList();
        error=null;
    }

    // 后台服务是进度的唯一来源，页面重建时可以直接恢复正在播放的曲目。
    static Map<String,Object> snapshot(){
        Map<String,Object> state=new HashMap<>();
        PlaybackService service=active;
        if(error!=null){ state.put("error",error); error=null; }
        if(service==null || queue.isEmpty()) return state;
        state.put("id",queue.get(index).get("id"));
        state.put("playing",service.wanted);
        state.put("ready",service.ready);
        if(service.ready) {
            state.put("position",service.player.getCurrentPosition());
            state.put("duration",service.player.getDuration());
        }
        return state;
    }

    // 页面、通知和媒体按键统一经过这里，暂停期间仍能定位或切歌。
    static void command(String action,Integer value){
        PlaybackService owner=active;
        if(owner==null || queue.isEmpty()) return;
        switch(action){
            case "next": owner.move(1); break;
            case "previous": owner.move(-1); break;
            case "play": owner.play(); break;
            case "pause": owner.pause(false); break;
            case "toggle": if(owner.wanted) owner.pause(false); else owner.play(); break;
            case "stop": owner.finishPlayback(); break;
            case "seek":
                if(owner.ready && value!=null){
                    int target=Math.max(0, Math.min(owner.player.getDuration(),value));
                    if(Build.VERSION.SDK_INT>=26) owner.player.seekTo(target,MediaPlayer.SEEK_CLOSEST);
                    else owner.player.seekTo(target);
                }
                break;
        }
    }

    // 拔出有线耳机或蓝牙断开时立即暂停，避免自动改用外放。
    private final BroadcastReceiver noisy=new BroadcastReceiver(){
        // 仅处理系统音频路由变更。
        @Override public void onReceive(Context context,Intent intent){
            if(AudioManager.ACTION_AUDIO_BECOMING_NOISY.equals(intent.getAction())) pause(false);
        }
    };

    // 临时中断允许恢复；永久失焦和手动暂停均清除恢复意图。
    private final AudioManager.OnAudioFocusChangeListener listener=change->{
        if(change==AudioManager.AUDIOFOCUS_GAIN){
            if(resume) play();
        } else if(change==AudioManager.AUDIOFOCUS_LOSS) pause(false);
        else if(wanted) pause(true);
    };

    // 注册系统会话供锁屏和蓝牙设备使用，无需启动新的Flutter页面。
    @Override public void onCreate(){
        super.onCreate();
        overlay=new BackgroundLyrics(this);
        active=this;
        audio=getSystemService(AudioManager.class);
        if(Build.VERSION.SDK_INT>=26){
            focus=new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attributes).setOnAudioFocusChangeListener(listener).build();
            getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel(CHANNEL,"音乐播放",NotificationManager.IMPORTANCE_LOW));
        }
        session=new MediaSession(this,"DIYListen");
        session.setCallback(new MediaSession.Callback(){
            // 耳机继续播放，复用当前解码位置。
            @Override public void onPlay(){command("play",null);}
            // 系统暂停要清除自动恢复。
            @Override public void onPause(){command("pause",null);}
            // 系统切换到下一曲，保持原队列。
            @Override public void onSkipToNext(){command("next",null);}
            // 系统回到上一曲，保持原队列。
            @Override public void onSkipToPrevious(){command("previous",null);}
            // 锁屏拖动使用音频的毫秒时间。
            @Override public void onSeekTo(long position){command("seek",(int)position);}
            // 从系统停止时释放所有播放资源。
            @Override public void onStop(){command("stop",null);}
        });
        session.setActive(true);
        IntentFilter filter=new IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY);
        if(Build.VERSION.SDK_INT>=33) registerReceiver(noisy,filter,RECEIVER_NOT_EXPORTED);
        else registerReceiver(noisy,filter);
    }

    // 播放命令只在用户操作后启动，系统终止进程时不自动重播。
    @Override public int onStartCommand(Intent intent,int flags,int startId){
        active=this;
        if(intent==null || queue.isEmpty()){ stopSelf(); return START_NOT_STICKY; }
        if("open".equals(intent.getAction())) open();
        else command(intent.getAction(),null);
        return START_NOT_STICKY;
    }

    // 本服务通过进程内命令和MediaSession控制，不开放跨应用绑定。
    @Override public IBinder onBind(Intent intent){return null;}

    // 自然完播和主动切歌均按点播时固定的队列循环。
    private void move(int delta){
        index=(index+delta+queue.size())%queue.size();
        open();
    }

    // 异步准备避免读取大文件时阻塞交互；所有回调都校验当前播放器实例。
    private void open(){
        releasePlayer();
        wanted=true;
        resume=false;
        cover=null;
        update(true);
        Map<String,Object> song=queue.get(index);
        try {
            MediaPlayer next=new MediaPlayer();
            player=next;
            next.setAudioAttributes(attributes);
            next.setWakeMode(this,PowerManager.PARTIAL_WAKE_LOCK);
            next.setDataSource(new File(root,(String)song.get("file")).getAbsolutePath());
            next.setOnPreparedListener(candidate->{
                if(candidate!=player) return;
                ready=true;
                if(wanted) play();
                tickLyrics();
                update(true);
            });
            next.setOnSeekCompleteListener(candidate->{if(candidate==player && ready) {update(false);tickLyrics();}});
            next.setOnCompletionListener(candidate->{if(candidate==player && wanted) move(1);});
            next.setOnErrorListener((candidate,what,extra)->{
                if(candidate==player) failed();
                return true;
            });
            next.prepareAsync();
            // 切歌时旧线程可能稍后才完成，以播放器实例隔离过期结果。
            File folder=root;
            new Thread(()->{
                TreeMap<Long,String> result=BackgroundLyrics.read(folder,(String)song.get("lyric"));
                clock.post(()->{if(next==player){captions=result;tickLyrics();}});
            }).start();
            String art=(String)song.get("cover");
            if(art!=null){
                File picture=new File(root,art);
                new Thread(()->loadCover(next,picture)).start();
            }
        } catch(Exception ex){failed();}
    }

    // 后台按比例解码通知封面，避免原始大图进入系统会话。
    private void loadCover(MediaPlayer owner,File picture){
        BitmapFactory.Options options=new BitmapFactory.Options();
        options.inJustDecodeBounds=true;
        BitmapFactory.decodeFile(picture.getPath(),options);
        options.inJustDecodeBounds=false;
        options.inSampleSize=1;
        while(Math.max(options.outWidth,options.outHeight)/options.inSampleSize>480) options.inSampleSize*=2;
        Bitmap bitmap=BitmapFactory.decodeFile(picture.getPath(),options);
        new Handler(Looper.getMainLooper()).post(()->{
            if(owner==player && bitmap!=null){cover=bitmap; update(true);}
        });
    }

    // 失败时停止而非无限轮转损坏文件，页面下次读取状态时可显示原因。
    private void failed(){
        error="无法播放这首歌，请检查文件或设备解码支持";
        finishPlayback();
    }

    // Android新版要求先进入前台再申请焦点，焦点被拒时保持暂停。
    private void play(){
        resume=false;
        wanted=true;
        if(!ready) return;
        update(false);
        int result=Build.VERSION.SDK_INT>=26?audio.requestAudioFocus(focus):
            audio.requestAudioFocus(listener,AudioManager.STREAM_MUSIC,AudioManager.AUDIOFOCUS_GAIN);
        if(result==AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {player.start(); tickLyrics();}
        else { wanted=false; error="当前无法获得音频焦点"; }
        update(false);
    }

    // 暂停后保留可恢复的系统通知，永久暂停主动交还音频焦点。
    private void pause(boolean temporary){
        wanted=false;
        resume=temporary;
        if(ready && player.isPlaying()) player.pause();
        if(!temporary) abandon();
        tickLyrics();
        update(false);
    }

    // 新旧安卓接口都按申请时的同一监听器释放焦点。
    private void abandon(){
        if(Build.VERSION.SDK_INT>=26) audio.abandonAudioFocusRequest(focus);
        else audio.abandonAudioFocus(listener);
    }

    // 通知操作使用显式不可变Intent，防止其他应用修改播放指令。
    private PendingIntent action(String name){
        return PendingIntent.getService(this,0,new Intent(this,PlaybackService.class)
            .setAction(name),PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    // 保持锁屏元数据、进度、按钮状态和前台通知一致，由系统时钟推演两次事件之间的进度。
    private void update(boolean metadata){
        if(queue.isEmpty() || active!=this) return;
        Map<String,Object> song=queue.get(index);
        String title=(String)song.get("title"), artist=(String)song.get("artist");
        String detail=currentLine.isEmpty()?artist:currentLine;
        if(metadata){
            MediaMetadata.Builder info=new MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE,title)
                // 部分系统媒体面板只读取歌手字段。后台保留歌手前缀并附上歌词，暂停和返回时恢复。
                .putString(MediaMetadata.METADATA_KEY_ARTIST,currentLine.isEmpty()?artist:
                    (artist.isEmpty()?currentLine:artist+" · "+currentLine))
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE,title)
                .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE,detail)
                .putString(MediaMetadata.METADATA_KEY_ALBUM,(String)song.get("album"))
                .putLong(MediaMetadata.METADATA_KEY_DURATION,ready?player.getDuration():0);
            if(cover!=null) info.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART,cover);
            session.setMetadata(info.build());
        }
        int state=!wanted?PlaybackState.STATE_PAUSED:ready?PlaybackState.STATE_PLAYING:PlaybackState.STATE_BUFFERING;
        session.setPlaybackState(new PlaybackState.Builder()
            .setActions(PlaybackState.ACTION_PLAY | PlaybackState.ACTION_PAUSE | PlaybackState.ACTION_PLAY_PAUSE |
                PlaybackState.ACTION_SKIP_TO_NEXT | PlaybackState.ACTION_SKIP_TO_PREVIOUS |
                PlaybackState.ACTION_STOP | PlaybackState.ACTION_SEEK_TO)
            .setState(state,ready?player.getCurrentPosition():0,ready && wanted?1f:0f).build());
        PendingIntent page=PendingIntent.getActivity(this,0,new Intent(this,MainActivity.class)
            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),PendingIntent.FLAG_IMMUTABLE);
        session.setSessionActivity(page);
        Notification.Builder note=Build.VERSION.SDK_INT>=26?new Notification.Builder(this,CHANNEL):new Notification.Builder(this);
        note.setContentTitle(title).setContentText(detail).setSmallIcon(R.drawable.note)
            .setContentIntent(page).setDeleteIntent(action("stop")).setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PUBLIC).setShowWhen(false).setOngoing(wanted)
            .setStyle(new Notification.MediaStyle().setMediaSession(session.getSessionToken()).setShowActionsInCompactView(0,1,2))
            .addAction(android.R.drawable.ic_media_previous,"上一首",action("previous"))
            .addAction(wanted?android.R.drawable.ic_media_pause:android.R.drawable.ic_media_play,wanted?"暂停":"播放",action("toggle"))
            .addAction(android.R.drawable.ic_media_next,"下一首",action("next"));
        if(cover!=null) note.setLargeIcon(cover);
        if(wanted && !foreground){startForeground(NOTICE,note.build());foreground=true;}
        else {
            if(!wanted && foreground){stopForeground(STOP_FOREGROUND_DETACH); foreground=false;}
            getSystemService(NotificationManager.class).notify(NOTICE,note.build());
        }
    }

    // 先断开旧实例的身份，防止异步封面或解码结束回调污染下一曲。
    private void releasePlayer(){
        clock.removeCallbacks(advance);
        overlay.hide();
        captions.clear();
        currentLine="";
        ready=false;
        if(player!=null){player.release();player=null;}
    }

    // 显式停止时立即清空状态，保留Android对服务销毁时机的管理。
    private void finishPlayback(){
        if(active==this) active=null;
        releasePlayer();
        stopSelf();
    }

    // 不保留过期的锁屏信息或通知。
    @Override public void onDestroy(){
        if(active==this) active=null;
        releasePlayer();
        abandon();
        unregisterReceiver(noisy);
        session.release();
        getSystemService(NotificationManager.class).cancel(NOTICE);
        super.onDestroy();
    }
}
