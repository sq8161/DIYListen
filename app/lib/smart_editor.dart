// 文件名：smart_editor.dart。功能：创建和编辑自定义智能媒体库。用途：选择项目内来源、组合条件并预览匹配结果。
import 'package:material_ui/material_ui.dart';
import 'catalog.dart';
import 'smart_library.dart';

class SmartEditor extends StatefulWidget {
  final SmartLibrary? initial;
  final List<Track> tracks;
  final List<SmartLibrary> libraries;
  // 编辑对话框使用独立草稿，取消时不改变原规则。
  const SmartEditor({
    super.key,
    this.initial,
    required this.tracks,
    required this.libraries,
  });
  // 每次打开时重新从持久化规则初始化草稿。
  @override
  State<SmartEditor> createState() => _SmartEditorState();
}

class _SmartEditorState extends State<SmartEditor> {
  late final TextEditingController name;
  late final List<Criterion> rules;
  late String folder;
  late bool matchAll;
  final rowKeys = <Key>[];
  // 初次创建以歌手精确匹配为默认值，适用于合唱成员。
  @override
  void initState() {
    super.initState();
    final original = widget.initial;
    name = TextEditingController(text: original?.name ?? '');
    rules = [...?original?.criteria];
    if (rules.isEmpty)
      rules.add(const Criterion(Field.artist, Comparison.equal, ''));
    for (final _ in rules) {
      rowKeys.add(UniqueKey());
    }
    folder = original?.folder ?? '';
    matchAll = original?.matchAll ?? true;
  }

  // 对话框移除后释放库名输入控制器。
  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  // 生成与持久化格式一致的规则，实时预览和保存使用同一个谓词。
  SmartLibrary get draft => SmartLibrary(
    name.text.trim(),
    List.of(rules),
    id: widget.initial?.id,
    folder: folder,
    matchAll: matchAll,
  );
  // 使库名、条件类型和输入合法后才允许保存。
  String? validate() {
    final current = draft;
    if (current.name.isEmpty) return '请输入智能库名称';
    for (final saved in widget.libraries) {
      if (saved.id != current.id &&
          saved.name.toLowerCase() == current.name.toLowerCase())
        return '已有同名智能库';
    }
    for (final rule in rules) {
      if (!rule.valid) return '请填写每条条件，评分范围为0至5';
    }
    return null;
  }

  // 修改某个条件时重算预览，切换字段时清空不再适用的比较值。
  void replace(int index, Criterion rule) {
    setState(() => rules[index] = rule);
  }

  // 文本字段可输入自由值，也能从当前曲库中选取已存在的属性。
  Widget condition(int index) {
    final item = rules[index];
    final numeric = item.field == Field.rating;
    final options = <String>{};
    for (final song in widget.tracks) {
      options.addAll(Criterion.valuesOf(song, item.field));
    }
    options.remove('');
    final choices = numeric
        ? ['0', '1', '2', '3', '4', '5']
        : (options.toList()..sort());
    // 在候选菜单选择后替换草稿并刷新输入框。
    void chooseValue(String value) {
      rowKeys[index] = UniqueKey();
      replace(index, Criterion(item.field, item.comparison, value));
    }

    return Row(
      key: rowKeys[index],
      children: [
        DropdownButton<Field>(
          value: item.field,
          items: [
            for (final field in Field.values)
              DropdownMenuItem(value: field, child: Text(field.label)),
          ],
          onChanged: (field) {
            rowKeys[index] = UniqueKey();
            replace(index, Criterion(field!, Comparison.equal, ''));
          },
        ),
        const SizedBox(width: 10),
        DropdownButton<Comparison>(
          value: item.comparison,
          items: [
            for (final comparison in [
              Comparison.equal,
              numeric ? Comparison.atLeast : Comparison.contains,
            ])
              DropdownMenuItem(
                value: comparison,
                child: Text(comparison.label),
              ),
          ],
          onChanged: (comparison) =>
              replace(index, Criterion(item.field, comparison!, item.value)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: TextFormField(
            initialValue: item.value,
            decoration: InputDecoration(
              hintText: numeric ? '0至5星' : '输入或选择',
              isDense: true,
              suffixIcon: choices.isEmpty
                  ? null
                  : PopupMenuButton<String>(
                      tooltip: '从现有属性选择',
                      icon: const Icon(Icons.arrow_drop_down),
                      onSelected: chooseValue,
                      itemBuilder: (_) => [
                        for (final value in choices)
                          PopupMenuItem(
                            value: value,
                            child: Text(
                              value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                    ),
            ),
            onChanged: (value) =>
                replace(index, Criterion(item.field, item.comparison, value)),
          ),
        ),
        IconButton(
          tooltip: '移除此条件',
          onPressed: rules.length > 1
              ? () => setState(() {
                  rowKeys.removeAt(index);
                  rules.removeAt(index);
                })
              : null,
          icon: const Icon(Icons.remove_circle_outline, size: 18),
        ),
      ],
    );
  }

  // 单击添加条件时保留前面已填写的规则。
  void addRule() {
    rowKeys.add(UniqueKey());
    setState(
      () => rules.add(const Criterion(Field.album, Comparison.equal, '')),
    );
  }

  // 对长规则列表提供滚动，保存按钮和歌曲数量始终可见。
  @override
  Widget build(BuildContext context) {
    final error = validate(), library = draft;
    final matched = widget.tracks.where(library.matches).length;
    return AlertDialog(
      title: Text(widget.initial == null ? '新建智能库' : '编辑智能库'),
      content: SizedBox(
        width: 500,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: '库名称',
                  hintText: '例如，我的无损收藏',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: folder,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '来源目录'),
                items: [
                  for (final source in SmartLibrary.folders(
                    widget.tracks,
                    folder,
                  ))
                    DropdownMenuItem(
                      value: source,
                      child: Text(
                        source.isEmpty ? '全部歌曲' : source,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (value) => setState(() => folder = value!),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  DropdownButton<bool>(
                    value: matchAll,
                    items: const [
                      DropdownMenuItem(value: true, child: Text('满足全部条件')),
                      DropdownMenuItem(value: false, child: Text('满足任一条件')),
                    ],
                    onChanged: (value) => setState(() => matchAll = value!),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: addRule,
                    icon: const Icon(Icons.add),
                    label: const Text('添加条件'),
                  ),
                ],
              ),
              for (int index = 0; index < rules.length; index++)
                condition(index),
              const SizedBox(height: 18),
              Text(
                error ?? '当前匹配$matched首歌曲，曲库变化后自动更新',
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: error == null
              ? () => Navigator.pop(context, library)
              : null,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
