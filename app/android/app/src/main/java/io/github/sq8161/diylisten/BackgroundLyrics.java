// 文件名：BackgroundLyrics.java。功能：独立读取当前歌曲的行时间和绘制顶部歌词。用途：Flutter页面停止后继续跟随原生播放时钟。
package io.github.sq8161.diylisten;

import android.app.KeyguardManager;
import android.content.Context;
import android.graphics.PixelFormat;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.PowerManager;
import android.provider.Settings;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.WindowManager;
import android.widget.TextView;
import java.io.*;
import java.util.TreeMap;
import java.util.regex.*;

final class BackgroundLyrics {
    private static final Pattern TIME=Pattern.compile("\\[(\\d+):(\\d{1,2})(?:[.:](\\d{1,3}))?\\]");
    private static final Pattern OFFSET=Pattern.compile("\\[offset:([+-]?\\d+)\\]",Pattern.CASE_INSENSITIVE);
    private final Context context;
    private final WindowManager windows;
    private TextView label;

    // 绑定服务生命周期，避免窗口持有已退出的播放页面。
    BackgroundLyrics(Context context){
        this.context=context;
        windows=context.getSystemService(WindowManager.class);
    }

    // 只解码当前曲目。连续标签复用整行，行内标签合并为一句，文件偏移与单曲校准分别处理。
    static TreeMap<Long,String> read(File root,String name){
        TreeMap<Long,String> lines=new TreeMap<>();
        if(name==null || name.isEmpty()) return lines;
        try {
            File file=new File(root,name).getCanonicalFile();
            if(!file.getPath().startsWith(new File(root,"lyric").getCanonicalPath()+File.separator)
                || !file.isFile() || file.length()>4194304) return lines;
            long offset=0;
            try(BufferedReader input=new BufferedReader(new InputStreamReader(new FileInputStream(file),"UTF-8"))){
                String line;
                while((line=input.readLine())!=null){
                    Matcher shift=OFFSET.matcher(line);
                    if(shift.find()) {offset=Long.parseLong(shift.group(1));break;}
                }
            }
            try(BufferedReader input=new BufferedReader(new InputStreamReader(new FileInputStream(file),"UTF-8"))){
                String line;
                while((line=input.readLine())!=null){
                    line=line.replaceAll("<(\\d+:\\d{1,2}(?:[.:]\\d{1,3})?)>","[$1]");
                    Matcher tags=TIME.matcher(line);
                    if(!tags.find()) continue;
                    String text=TIME.matcher(line.substring(tags.end())).replaceAll("").trim();
                    int end=tags.end();
                    do {
                        if(tags.start()>end && !line.substring(end,tags.start()).trim().isEmpty()) break;
                        String fraction=tags.group(3);
                        int ms=fraction==null?0:Integer.parseInt((fraction+"000").substring(0,3));
                        long stamp=(Long.parseLong(tags.group(1))*60+Integer.parseInt(tags.group(2)))*1000+ms;
                        lines.put(stamp-offset,text);
                        end=tags.end();
                    } while(tags.find());
                }
            }
        } catch(IOException | RuntimeException ignored){lines.clear();}
        return lines;
    }

    // 仅后台播放且屏幕解锁时展示。窗口不接收触摸，不抢焦点，系统负责为状态栏和刘海留出安全区。
    void display(String text,boolean enabled){
        if(!enabled || text.isEmpty() || !Settings.canDrawOverlays(context)
            || !context.getSystemService(PowerManager.class).isInteractive()
            || context.getSystemService(KeyguardManager.class).isKeyguardLocked()){
            hide();
            return;
        }
        if(label!=null && text.contentEquals(label.getText())) return;
        try {
            if(label==null){
                int unit=Math.max(1,Math.round(context.getResources().getDisplayMetrics().density*4));
                TextView view=new TextView(context);
                view.setSingleLine();
                view.setTextSize(13);
                view.setMaxWidth((int)(context.getResources().getDisplayMetrics().widthPixels*0.85));
                view.setEllipsize(TextUtils.TruncateAt.END);
                view.setTextColor(0xff86f5dc);
                view.setPadding(3*unit,unit,3*unit,unit);
                GradientDrawable pill=new GradientDrawable();
                pill.setColor(0xef10151e);
                pill.setCornerRadius(5*unit);
                view.setBackground(pill);
                WindowManager.LayoutParams params=new WindowManager.LayoutParams(-2,-2,
                    Build.VERSION.SDK_INT>=26?WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY:WindowManager.LayoutParams.TYPE_PHONE,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE,
                    PixelFormat.TRANSLUCENT);
                params.gravity=Gravity.TOP | Gravity.CENTER_HORIZONTAL;
                params.y=unit;
                params.alpha=0.78f;
                windows.addView(view,params);
                label=view;
            }
            label.setText(text);
        } catch(RuntimeException denied){hide();}
    }

    // 系统可能在用户撤销权限时先移除窗口，重复清理不应打断播放。
    void hide(){
        if(label==null) return;
        try {windows.removeViewImmediate(label);} catch(RuntimeException ignored){}
        label=null;
    }
}
