// 文件名：smart_editor.dart。功能：创建和编辑自定义智能媒体库。用途：选择项目内来源、组合条件并预览匹配结果。
import 'package:material_ui/material_ui.dart';
import 'catalog.dart';
import 'smart_library.dart';

class SmartEditor extends StatefulWidget {
  final SmartLibrary? initial;
  final List<Track> tracks;
  final List<Track>? currentTracks;
  final RuleContext contextData;
  final List<SmartLibrary> libraries;
  // 编辑对话框使用独立草稿，取消时不改变原规则。
  const SmartEditor({
    super.key,
    this.initial,
    required this.tracks,
    this.currentTracks,
    this.contextData = const RuleContext(),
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
  final optionsByField = <Field, List<String>>{};
  // 从当前来源收集不重复的候选值，避免每次输入都重新遍历和排序整库。
  List<String> suggestions(Field field) =>
      optionsByField.putIfAbsent(field, () {
        if (field == Field.rating) return ['0', '1', '2', '3', '4', '5'];
        if (field.numeric && field != Field.year || field.flag) return [];
        final options = <String>{};
        for (final track in widget.tracks) {
          options.addAll(Criterion.valuesOf(track, field));
          if (options.length > 300) return [];
        }
        options.remove('');
        return options.toList()..sort();
      });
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
      if (!rule.valid) return '请检查条件，评分为0至5，年份为1至9999';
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
    final numeric = item.field.numeric;
    final choices = suggestions(item.field);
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
            if (field != null)
              replace(
                index,
                Criterion(field, Comparison.equal, field.flag ? 'yes' : ''),
              );
          },
        ),
        const SizedBox(width: 10),
        DropdownButton<Comparison>(
          value: item.comparison,
          items: [
            for (final comparison in item.field.operators)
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
          child: item.comparison.unary
              ? const Text('无需填写')
              : item.field.flag
              ? DropdownButton<String>(
                  value: item.value,
                  isExpanded: true,
                  items: [
                    DropdownMenuItem(
                      value: 'yes',
                      child: Text(item.field == Field.favorite ? '已喜欢' : '已有'),
                    ),
                    DropdownMenuItem(
                      value: 'no',
                      child: Text(item.field == Field.favorite ? '未喜欢' : '缺失'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) chooseValue(value);
                  },
                )
              : TextFormField(
                  initialValue: item.value,
                  decoration: InputDecoration(
                    hintText: item.field == Field.rating
                        ? '0至5星'
                        : item.field == Field.year
                        ? '如2024'
                        : numeric
                        ? '非负整数'
                        : '输入或选择',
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
                  onChanged: (value) => replace(
                    index,
                    Criterion(item.field, item.comparison, value),
                  ),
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
    final temporary = widget.currentTracks != null;
    final ready = rules.every((item) => item.valid);
    // 临时筛选叠加搜索和已有来源，建库只保存显式规则，分别显示两种数量。
    bool accepts(Track track) => library.matches(track, widget.contextData);
    final matched = ready ? widget.tracks.where(accepts).length : 0;
    final current = ready ? widget.currentTracks?.where(accepts).length : 0;
    return AlertDialog(
      title: Text(
        temporary
            ? '高级筛选'
            : widget.initial == null
            ? '新建智能库'
            : '编辑智能库',
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: !temporary,
                decoration: InputDecoration(
                  labelText: temporary ? '另存为智能库时填写名称' : '库名称',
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
                temporary
                    ? !ready
                          ? '请填写有效条件，数值使用非负整数，评分最高5星'
                          : '当前列表匹配$current首 · 另存为智能库匹配$matched首\n另存时只使用来源目录和已填条件，不包含搜索词及当前列表限制。'
                    : error ?? '当前匹配$matched首歌曲，曲库变化后自动更新',
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (temporary && widget.initial != null)
          TextButton(
            onPressed: () => Navigator.pop(context, const SmartLibrary('', [])),
            child: const Text('清除筛选'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        if (temporary && error != null && name.text.trim().isNotEmpty && ready)
          Text(error),
        if (temporary)
          FilledButton.tonal(
            onPressed: error == null
                ? () => Navigator.pop(context, library)
                : null,
            child: const Text('另存为智能库'),
          ),
        if (temporary)
          FilledButton(
            onPressed: ready
                ? () => Navigator.pop(
                    context,
                    SmartLibrary(
                      '',
                      library.criteria,
                      folder: folder,
                      matchAll: matchAll,
                    ),
                  )
                : null,
            child: const Text('应用筛选'),
          )
        else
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
