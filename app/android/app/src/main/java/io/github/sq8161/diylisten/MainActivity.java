// 文件名：MainActivity.java。功能：连接Flutter、系统目录选择器与播放服务。用途：在用户授权的范围内只读导入音乐项目。
package io.github.sq8161.diylisten;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.Uri;
import android.provider.DocumentsContract;
import android.provider.DocumentsContract.Document;
import java.io.*;
import java.util.*;
import java.util.concurrent.Executors;
import java.util.concurrent.ExecutorService;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.MethodCall;

public class MainActivity extends FlutterActivity {
    private static final int CHOOSE = 71;
    private final ExecutorService copier = Executors.newSingleThreadExecutor();
    private MethodChannel.Result picking;
    private File pending;
    private MethodChannel.Result scanning;

    // 页面重新可见时，隐藏顶部歌词条并恢复普通通知。
    @Override protected void onStart(){
        super.onStart();
        PlaybackService.visibility(true);
    }

    // 完全离开应用后才显示，避免与前台的流式歌词叠加。
    @Override protected void onStop(){
        PlaybackService.visibility(false);
        super.onStop();
    }

    // 只暴露业务操作。文件读写在独立线程执行，播放不依赖页面是否仍存活。
    @Override public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        new MethodChannel(engine.getDartExecutor().getBinaryMessenger(),"diylisten/mobile")
                .setMethodCallHandler(this::dispatch);
    }

    // 仅从应用私有偏好中恢复上次成功提交的目录。
    private File current() {
        String name = getPreferences(0).getString("library",null);
        return name == null ? null : new File(getFilesDir(),name);
    }

    // 所有播放请求通过同一个服务处理，避免恢复Activity时启动两份队列。
    private void dispatch(MethodCall call, MethodChannel.Result reply) {
        try {
            switch(call.method) {
                case "overlayStatus":
                    reply.success(getSharedPreferences("lyrics",0).getBoolean("overlay",false)
                        && android.provider.Settings.canDrawOverlays(this));
                    return;
                case "overlay":
                    boolean enable=Boolean.TRUE.equals(call.arguments);
                    getSharedPreferences("lyrics",0).edit().putBoolean("overlay",enable).apply();
                    if(enable && !android.provider.Settings.canDrawOverlays(this)){
                        startActivity(new Intent(android.provider.Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:"+getPackageName())));
                    }
                    break;
                case "delay":
                    PlaybackService.adjust(call.argument("id"),call.argument("delay"));
                    break;
                case "license":
                    try(InputStream input=getAssets().open("LICENSE");
                        ByteArrayOutputStream license=new ByteArrayOutputStream()){
                        byte[] bytes=new byte[4096];
                        int count;
                        while((count=input.read(bytes))!=-1) license.write(bytes,0,count);
                        reply.success(license.toString("UTF-8"));
                    }
                    return;
                case "scanPair":
                    if(scanning != null) throw new IOException("正在扫码");
                    new com.google.zxing.integration.android.IntentIntegrator(this)
                        .setDesiredBarcodeFormats("QR_CODE").setOrientationLocked(false)
                        .setBeepEnabled(false).setPrompt("扫描电脑端的配对二维码").initiateScan();
                    scanning=reply;
                    return;
                case "deviceName":
                    reply.success(android.os.Build.MODEL);
                    return;
                case "syncHome":
                    reply.success(getFilesDir().getAbsolutePath());
                    return;
                case "space":
                    reply.success(getFilesDir().getUsableSpace());
                    return;
                case "stage":
                    if(pending!=null || picking!=null) throw new IOException("已有导入任务");
                    File stage=new File(getFilesDir(),"library-"+UUID.randomUUID());
                    if(!stage.mkdir()) throw new IOException("不能创建同步目录");
                    pending=stage;
                    reply.success(stage.getAbsolutePath());
                    return;
                case "root":
                    File root = current();
                    reply.success(root == null ? null : root.getPath());
                    return;
                case "pick":
                    if (picking != null) throw new IllegalStateException("正在导入，请稍候");
                    startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), CHOOSE);
                    picking = reply;
                    return;
                case "commit":
                    if (pending == null || !pending.getPath().equals(call.arguments))
                        throw new IOException("导入目录已失效");
                    File previous = current();
                    if(!getPreferences(0).edit().putString("library",pending.getName()).commit())
                        throw new IOException("无法保存曲库位置");
                    PlaybackService.stopCurrent();
                    pending = null;
                    if(previous != null) copier.execute(() -> discard(previous));
                    break;
                case "discard":
                    File failed = pending;
                    pending = null;
                    if (failed != null) copier.execute(() -> discard(failed));
                    break;
                case "play":
                    PlaybackService.start(this,current(),call.argument("queue"),call.argument("index"));
                    break;
                case "command":
                    PlaybackService.command(call.argument("action"),call.argument("value"));
                    break;
                case "state":
                    reply.success(PlaybackService.snapshot());
                    return;
                default: reply.notImplemented(); return;
            }
            reply.success(null);
        } catch (Exception failure) {
            reply.error("mobile",failure.getMessage(),null);
        }
    }

    // 先复制到本次创建的独立目录。只有Dart层成功打开索引后才提交，取消选择保留原库。
    @Override protected void onActivityResult(int code,int result,Intent intent) {
        super.onActivityResult(code,result,intent);
        if(scanning!=null) {
            com.google.zxing.integration.android.IntentResult resultCode =
                com.google.zxing.integration.android.IntentIntegrator.parseActivityResult(code,result,intent);
            if(resultCode!=null){
                scanning.success(resultCode.getContents());
                scanning=null;
                return;
            }
        }
        if(code != CHOOSE || picking == null) return;
        Uri tree = intent == null ? null : intent.getData();
        if(result != Activity.RESULT_OK || tree == null) {
            picking.success(null);
            picking=null;
            return;
        }
        copier.execute(() -> {
            File stage = new File(getFilesDir(),"library-"+UUID.randomUUID());
            try {
                if(!stage.mkdir()) throw new IOException("无法创建曲库副本");
                copyTree(tree,DocumentsContract.getTreeDocumentId(tree),stage,"",0,new HashSet<>());
                if(!new File(stage,"music").isDirectory()) throw new IOException("请选择包含music文件夹的曲库根目录");
                for(String folder : new String[]{"cover","lyric"}) {
                    File dir = new File(stage,folder);
                    if(!dir.isDirectory() && !dir.mkdir()) throw new IOException("资源目录不可用");
                }
                runOnUiThread(() -> {
                    if(isDestroyed()) { new Thread(() -> discard(stage)).start(); return; }
                    pending = stage;
                    picking.success(stage.getPath());
                    picking=null;
                });
            } catch(Exception failure) {
                discard(stage);
                runOnUiThread(() -> {
                    picking.error("import","导入失败："+failure.getMessage(),null);
                    picking=null;
                });
            }
        });
    }

    // SAF只提供文档标识，不假设它是磁盘路径。逐段验证文件名，拒绝循环目录、同名冲突和未关闭的数据库。
    private void copyTree(Uri tree,String parent,File dest,String kind,int depth,Set<String> seen) throws IOException {
        if(depth>48 || !seen.add(parent)) throw new IOException("目录嵌套过深或重复");
        Uri children=DocumentsContract.buildChildDocumentsUriUsingTree(tree,parent);
        String[] columns={Document.COLUMN_DOCUMENT_ID,Document.COLUMN_DISPLAY_NAME,Document.COLUMN_MIME_TYPE,Document.COLUMN_SIZE};
        try(Cursor cursor=getContentResolver().query(children,columns,null,null,null)) {
            if(cursor==null) throw new IOException("无法读取目录，请检查授权");
            while(cursor.moveToNext()) {
                String id=cursor.getString(0), name=cursor.getString(1);
                if(name==null || name.isEmpty() || name.contains("/") || name.contains("\\") ||
                        name.contains(":") || name.equals(".") || name.equals("..")) throw new IOException("无效文件名");
                boolean directory=Document.MIME_TYPE_DIR.equals(cursor.getString(2));
                File target=new File(dest,name);
                if(depth==0) {
                    if(name.startsWith("DIYListen.sqlite3-")) throw new IOException("请完全退出电脑版后再复制曲库");
                    if(directory ? !name.matches("music|lyric|cover") : !name.equals("DIYListen.sqlite3")) continue;
                }
                if(directory) {
                    if(!target.mkdir()) throw new IOException("目录名称冲突："+name);
                    copyTree(tree,id,target,depth==0?name:kind,depth+1,seen);
                    continue;
                }
                String ext=name.substring(name.lastIndexOf('.')+1).toLowerCase(Locale.ROOT);
                if(depth>0 && !(kind.equals("music") ? ext.matches("mp3|flac|wav|ogg|m4a|opus|aac")
                        : kind.equals("cover") ? ext.matches("jpg|jpeg|webp|png") : ext.matches("txt|lrc"))) continue;
                if(!target.createNewFile()) throw new IOException("文件名称冲突："+name);
                Uri document=DocumentsContract.buildDocumentUriUsingTree(tree,id);
                try(InputStream input=getContentResolver().openInputStream(document);
                    FileOutputStream output=new FileOutputStream(target)) {
                    if(input==null) throw new IOException("无法打开："+name);
                    byte[] buffer=new byte[131072];
                    int count;
                    while((count=input.read(buffer))!=-1) output.write(buffer,0,count);
                }
                if(!cursor.isNull(3) && cursor.getLong(3)>0 && cursor.getLong(3)!=target.length())
                    throw new IOException("文件未完整复制："+name);
            }
        }
    }

    // 仅清理由本应用创建的失败或被用户确认替换的私有副本，永远不向文档提供方发送删除请求。
    private void discard(File root) {
        if(root.getParentFile()!=null && root.getParentFile().equals(getFilesDir()) &&
                root.getName().startsWith("library-") && !root.equals(current())) removeCopy(root);
    }

    // 递归处理私有副本的普通子项，退出时已无播放器引用旧文件。
    private void removeCopy(File entry) {
        File[] children=entry.listFiles();
        if(children!=null) for(File child: children) removeCopy(child);
        entry.delete();
    }

    // 关闭导入线程池，独立的前台音乐服务仍可处理锁屏控制。
    @Override protected void onDestroy(){
        copier.shutdown();
        super.onDestroy();
    }
}
