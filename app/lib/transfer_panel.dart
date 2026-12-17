// 文件名：transfer_panel.dart。功能：选择项目目录并导出便携副本。用途：统一列表多选与设置中心的迁移入口。
import 'package:flutter/foundation.dart' show compute;
import 'package:material_ui/material_ui.dart';
import 'catalog.dart';
import 'desktop_settings.dart';
import 'library_model.dart';
import 'portable.dart';

// 只有显式选择并通过目录检查的项目才交给主窗口重载，取消时保留当前播放。
Future<void> chooseProject(
  LibraryModel model,
  Future<void> Function(String) open,
) async {
  if (model.writing) return;
  try {
    final folder = await DesktopController.channel.invokeMethod<String>(
      'folder',
    );
    if (folder == null || model.closed || model.writing) return;
    final root = projectPath(folder);
    await open(root);
  } catch (error) {
    if (!model.closed) model.showError('打开曲库失败：$error');
  }
}

// 对整个库和选中列表使用同一流程，操作开始时固定歌曲编号。
Future<void> showExport(
  BuildContext context,
  LibraryModel model,
  List<Track> songs,
) async {
  if (model.writing || songs.isEmpty) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ExportDialog(model, songs.map(LibraryModel.idOf).toSet()),
  );
}

class _ExportDialog extends StatefulWidget {
  final LibraryModel model;
  final Set<int> ids;
  // 仅记录选中项，等待已开始的扫描结束后再解析实际文件。
  const _ExportDialog(this.model, this.ids);
  // 进度和错误只属于本次导出。
  @override
  State<_ExportDialog> createState() => _ExportDialogState();
}

class _ExportDialogState extends State<_ExportDialog> {
  bool busy = false;
  String message = '';
  ExportResult? completed;

  // 短暂冻结索引提交，后台工作隔离区负责流式校验，完成或失败后恢复积压的文件通知。
  Future<void> start() async {
    final model = widget.model;
    if (busy || model.writing) return;
    setState(() {
      busy = true;
      message = '请选择当前项目之外的目标文件夹。';
    });
    bool locked = false;
    try {
      final parent = await DesktopController.channel.invokeMethod<String>(
        'folder',
      );
      if (!mounted || parent == null || model.writing) return;
      locked = true;
      model.writing = true;
      model.monitor.suspended = true;
      setState(() => message = '正在生成副本并逐个校验文件，请稍候…');
      while (model.monitor.busy) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      model.flush();
      if (model.dirty) throw StateError('播放记录保存失败');
      final catalog = model.catalog!;
      final songs = widget.ids.map(model.find).whereType<Track>().toList();
      if (songs.length != widget.ids.length) throw StateError('曲库已变化，请重新选择');
      final ExportPlan plan = (
        root: model.root,
        parent: parent,
        tracks: songs,
        covers: catalog.covers,
        lyrics: catalog.lyrics,
      );
      final result = await compute(exportProject, plan);
      completed = result;
      message =
          '已复制${result.files}个媒体文件及数据库。${result.missing == 0 ? "" : "有${result.missing}个手动绑定的资源缺失。"}\n在另一台电脑上使用“打开曲库”选择下方目录。\n\n${result.folder}';
    } catch (error) {
      message = '导出失败：$error';
    } finally {
      if (locked && !model.closed) model.resumeAfterWrite();
      if (mounted) setState(() => busy = false);
    }
  }

  // 明确说明复制范围，完成后的绝对路径可直接复制到资源管理器。
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: AlertDialog(
      title: Text(completed == null ? '导出便携曲库' : '导出完成'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (completed == null)
                Text(
                  '将在目标位置新建文件夹，复制${widget.ids.length}首歌曲、匹配的封面和歌词，并保留歌单名称、智能库、设置和这些歌曲的记录。原文件不变，副本不含播放器。',
                ),
              if (message.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: SelectableText(message),
                ),
              if (busy) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: Text(completed == null ? '取消' : '完成'),
        ),
        if (completed == null)
          FilledButton(
            onPressed: busy ? null : start,
            child: const Text('选择目标并导出'),
          ),
      ],
    ),
  );
}
