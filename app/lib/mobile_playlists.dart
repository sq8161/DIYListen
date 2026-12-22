// 文件名：mobile_playlists.dart。功能：管理手机手选与属性歌单。用途：独立持久化手机选择，避免同步桌面列表时被替换。
part of 'mobile.dart';

class PhoneList {
  final int? id;
  final String name;
  final List<int> ids;
  final List<Criterion> rules;
  // 手选歌单保留勾选顺序，动态歌单按当前曲库重新匹配。
  const PhoneList(this.name, this.ids, this.rules, {this.id});
  // 保留暂时离线的编号，恢复歌曲后自动回到原歌单。
  List<Track> resolve(Map<int, Track> songs, RuleContext context) =>
      rules.isEmpty
      ? ids.map((id) => songs[id]).whereType<Track>().toList()
      : songs.values
            .where((song) => rules.every((rule) => rule.matches(song, context)))
            .toList();
}

class PhoneLists {
  final LibraryStore store;
  final entries = <PhoneList>[];
  // 同步副本从手机数据库克隆，仅替换桌面列表，独立表无需映射电脑主键。
  PhoneLists(this.store) {
    store.db.execute(
      'CREATE TABLE IF NOT EXISTS phone_lists(id INTEGER PRIMARY KEY,name TEXT NOT NULL,tracks TEXT NOT NULL,rules TEXT NOT NULL)',
    );
    for (final row in store.db.select(
      'SELECT * FROM phone_lists ORDER BY id DESC',
    )) {
      try {
        entries.add(
          PhoneList(row['name'], List<int>.from(jsonDecode(row['tracks'])), [
            for (final rule in jsonDecode(row['rules']))
              Criterion.fromMap(rule),
          ], id: row['id']),
        );
      } on Object {
        continue;
      }
    }
  }
  // 一条语句提交完整歌单，写入成功后再更新内存，返回主页对应的位置。
  int save(PhoneList list) {
    if (list.name.trim().isEmpty ||
        entries.any(
          (other) =>
              other.id != list.id && keyOf(other.name) == keyOf(list.name),
        ))
      throw StateError('请填写未使用的歌单名');
    if (list.rules.any((rule) => !rule.valid)) throw StateError('请检查筛选条件');
    store.db.execute('INSERT OR REPLACE INTO phone_lists VALUES(?,?,?,?)', [
      list.id,
      list.name,
      jsonEncode(list.ids),
      jsonEncode(list.rules),
    ]);
    final saved = PhoneList(
      list.name,
      list.ids,
      list.rules,
      id: list.id ?? store.db.lastInsertRowId,
    );
    final index = entries.indexWhere((entry) => entry.id == saved.id);
    if (index < 0) {
      entries.insert(0, saved);
      return 2;
    }
    entries[index] = saved;
    return index + 2;
  }

  // 只移除手机歌单定义，保留原文件、收藏和评分。
  void remove(PhoneList item) {
    store.db.execute('DELETE FROM phone_lists WHERE id=?', [item.id]);
    entries.remove(item);
  }
}

class _PlaylistEditor extends StatefulWidget {
  final PhoneLibrary project;
  final PhoneList? original;
  final String query;
  // 新建时沿用搜索词，编辑时保留完整手选项和原有条件。
  const _PlaylistEditor(this.project, this.original, this.query);
  // 关闭页面即可放弃未保存的草稿。
  @override
  State<_PlaylistEditor> createState() => _PlaylistEditorState();
}

class _PlaylistEditorState extends State<_PlaylistEditor> {
  late final name = TextEditingController(text: widget.original?.name);
  late final query = TextEditingController(
    text: widget.original == null ? widget.query : '',
  );
  late final selected = {...?widget.original?.ids};
  late final rules = [...?widget.original?.rules];
  late bool automatic = rules.isNotEmpty;
  // 释放编辑页文本资源，不修改首页搜索框。
  @override
  void dispose() {
    name.dispose();
    query.dispose();
    super.dispose();
  }

  // 删除须单独确认，关闭后回到全部歌曲。
  Future<void> remove() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('删除手机歌单？'),
        content: Text('将移除“${widget.original!.name}”，歌曲文件和收藏会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      widget.project.local.remove(widget.original!);
      Navigator.pop(context, 0);
    } catch (_) {
      notice('删除失败，请重试');
    }
  }

  // 就地反馈校验失败，保留用户输入。
  void notice(String reason) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(reason)));
  // 不允许保存无条件的动态歌单，允许当前零匹配以接收未来新增歌曲。
  void save() {
    if (automatic && (rules.isEmpty || rules.any((rule) => !rule.valid))) {
      notice('请填写有效的筛选条件');
      return;
    }
    if (!automatic && selected.isEmpty) {
      notice('请至少选择一首歌曲');
      return;
    }
    try {
      final page = widget.project.local.save(
        PhoneList(
          name.text.trim(),
          automatic ? [] : selected.toList(),
          automatic ? rules.toList() : [],
          id: widget.original?.id,
        ),
      );
      Navigator.pop(context, page);
    } on StateError catch (error) {
      notice(error.message);
    } catch (_) {
      notice('保存歌单失败，请重试');
    }
  }

  // 每个新条件先提供歌手包含匹配，其他字段根据数据类型限制操作。
  void addRule() => rules.add(
    Criterion(
      Field.artist,
      Comparison.contains,
      rules.isEmpty ? widget.query : '',
    ),
  );
  // 按字段选择适配的控件，避免切换类型后保留不合法的旧值。
  Widget condition(int index) {
    final rule = rules[index], field = rule.field;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: DropdownButton<Field>(
                  isExpanded: true,
                  value: field,
                  items: [
                    for (final choice in Field.values)
                      if (choice != Field.plays)
                        DropdownMenuItem(
                          value: choice,
                          child: Text(choice.label),
                        ),
                  ],
                  onChanged: (value) {
                    if (value != null)
                      setState(
                        () => rules[index] = Criterion(
                          value,
                          value.operators.first,
                          value.flag ? 'yes' : '',
                        ),
                      );
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButton<Comparison>(
                  isExpanded: true,
                  value: rule.comparison,
                  items: [
                    for (final choice in field.operators)
                      DropdownMenuItem(
                        value: choice,
                        child: Text(choice.label),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null)
                      setState(
                        () =>
                            rules[index] = Criterion(field, value, rule.value),
                      );
                  },
                ),
              ),
              IconButton(
                tooltip: '移除条件',
                onPressed: () => setState(() => rules.removeAt(index)),
                icon: const Icon(Icons.remove_circle_outline),
              ),
            ],
          ),
          if (field.flag)
            DropdownButton<String>(
              isExpanded: true,
              value: rule.value,
              items: const [
                DropdownMenuItem(value: 'yes', child: Text('是')),
                DropdownMenuItem(value: 'no', child: Text('否')),
              ],
              onChanged: (value) {
                if (value != null)
                  setState(
                    () =>
                        rules[index] = Criterion(field, rule.comparison, value),
                  );
              },
            )
          else if (!rule.comparison.unary)
            TextFormField(
              key: ValueKey((index, field, rules.length)),
              initialValue: rule.value,
              keyboardType: field.numeric
                  ? TextInputType.number
                  : TextInputType.text,
              decoration: InputDecoration(
                hintText: field == Field.rating
                    ? '输入0至5的整数'
                    : '输入${field.label}',
                isDense: true,
                border: const OutlineInputBorder(),
              ),
              onChanged: (value) => setState(
                () => rules[index] = Criterion(field, rule.comparison, value),
              ),
            ),
        ],
      ),
    );
  }

  // 使用单个可滚动视图，键盘弹出时仍能浏览选项，手选列表按需构建。
  @override
  Widget build(BuildContext context) {
    final project = widget.project;
    final songs = automatic
        ? PhoneList('', [], rules).resolve(project.songs, project.context)
        : mobileSearch(project.catalog.tracks, query.text);
    final all =
        songs.isNotEmpty && songs.every((song) => selected.contains(song.id));
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.original == null ? '新建歌单' : '编辑歌单'),
        actions: [
          if (widget.original != null)
            IconButton(
              onPressed: remove,
              tooltip: '删除歌单',
              icon: const Icon(Icons.delete_outline),
            ),
          TextButton(onPressed: save, child: const Text('保存')),
        ],
      ),
      body: SafeArea(
        child: CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: name,
                      maxLength: 40,
                      decoration: const InputDecoration(
                        labelText: '歌单名称',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, label: Text('手动选歌')),
                        ButtonSegment(value: true, label: Text('属性筛选')),
                      ],
                      selected: {automatic},
                      onSelectionChanged: (value) => setState(() {
                        automatic = value.first;
                        if (automatic && rules.isEmpty) addRule();
                      }),
                    ),
                    const SizedBox(height: 16),
                    if (automatic) ...[
                      const Text(
                        '同时满足以下条件，曲库变化后自动更新',
                        style: TextStyle(color: Colors.white70),
                      ),
                      for (int i = 0; i < rules.length; i++) condition(i),
                      TextButton.icon(
                        onPressed: () => setState(addRule),
                        icon: const Icon(Icons.add),
                        label: const Text('添加条件'),
                      ),
                      Text(
                        '匹配${songs.length}首歌曲',
                        style: const TextStyle(color: _mint),
                      ),
                    ] else ...[
                      TextField(
                        controller: query,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          hintText: '搜索歌曲、歌手、专辑',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () => setState(query.clear),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Text(
                            '已选${selected.length}首',
                            style: const TextStyle(color: _mint),
                          ),
                          const Spacer(),
                          TextButton(
                            onPressed: () => setState(() {
                              final ids = songs.map((song) => song.id);
                              if (all) {
                                selected.removeAll(ids);
                              } else {
                                selected.addAll(ids);
                              }
                            }),
                            child: Text(all ? '取消全选' : '全选结果'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SliverList.builder(
              itemCount: songs.length,
              itemBuilder: (_, i) {
                final song = songs[i];
                final title = Text(
                      song.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle = Text(
                      '${song.artist} · ${song.album}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    );
                if (automatic)
                  return ListTile(title: title, subtitle: subtitle);
                return CheckboxListTile(
                  title: title,
                  subtitle: subtitle,
                  value: selected.contains(song.id),
                  onChanged: (value) => setState(() {
                    if (value == true) {
                      selected.add(song.id);
                    } else {
                      selected.remove(song.id);
                    }
                  }),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
