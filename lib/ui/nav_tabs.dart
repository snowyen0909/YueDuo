// 導覽列的分頁：編號固定（IndexedStack 用），順序與是否顯示由使用者設定。

import 'package:flutter/material.dart';

import '../services/app_locale.dart';
import '../store.dart';

/// 編號 → (圖示, 選中圖示, 名稱)
const navTabs = [
  (Icons.auto_stories_outlined, Icons.auto_stories, '書架'),
  (Icons.explore_outlined, Icons.explore, '發現'),
  (Icons.rss_feed_outlined, Icons.rss_feed, '訂閱'),
  (Icons.hub_outlined, Icons.hub, '書源'),
  (Icons.insights_outlined, Icons.insights, '統計'),
  (Icons.person_outline, Icons.person, '我的'),
  (Icons.travel_explore_outlined, Icons.travel_explore, '瀏覽'),
];

/// 預設順序：書架、發現、瀏覽、書源、我的（訂閱預設隱藏）
const defaultTabOrder = [0, 1, 6, 3, 2, 4, 5];

/// 預設隱藏的分頁：訂閱（可從「我的」進入，或到「調整導覽列」開啟）
const defaultHiddenTabs = [2];

/// 不放在導覽列的分頁：閱讀統計改從「我的」上方的本週閱讀卡進入
const notInNav = {4};

/// 書架與「我的」一定要顯示（設定都在「我的」裡）
bool tabRequired(int i) => i == 0 || i == 5;

/// 使用者排的順序；少了的分頁（例如新版加的）補在後面
List<int> tabOrder() {
  final saved = (AppStore.instance.get<List?>('tabOrder') ?? const []).whereType<num>().map((e) => e.toInt()).where((i) => i >= 0 && i < navTabs.length);
  final out = <int>[];
  for (final i in saved) {
    if (!out.contains(i) && !notInNav.contains(i)) out.add(i);
  }
  for (final i in defaultTabOrder) {
    if (!out.contains(i) && !notInNav.contains(i)) out.add(i);
  }
  return out;
}

Set<int> hiddenTabs() {
  final saved = AppStore.instance.get<List?>('hiddenTabs');
  if (saved == null) return defaultHiddenTabs.toSet();
  return saved.whereType<num>().map((e) => e.toInt()).toSet();
}

/// 導覽列要顯示的分頁，依使用者的順序
List<int> visibleTabs() {
  final hidden = hiddenTabs();
  return [for (final i in tabOrder()) if (tabRequired(i) || !hidden.contains(i)) i];
}

/// 調整導覽列：拖曳排序、開關分頁
class NavTabsPage extends StatelessWidget {
  const NavTabsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final order = tabOrder();
        final hidden = hiddenTabs();
        return Scaffold(
          appBar: AppBar(
            title: Text(tr('調整導覽列')),
            actions: [
              TextButton(
                onPressed: () {
                  store.settings.remove('tabOrder');
                  store.settings.remove('navLabels');
                  store.set('hiddenTabs', List<int>.from(defaultHiddenTabs));
                },
                child: Text(tr('恢復預設')),
              ),
            ],
          ),
          body: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: Text(tr('拖曳把手排序；關掉的分頁可從「我的」進入。'),
                  style: TextStyle(color: cs.onSurfaceVariant, fontSize: 13, height: 1.5)),
            ),
            ListTile(
              leading: const Icon(Icons.space_bar),
              title: Text(tr('導覽列文字')),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: 'selected', label: Text(tr('選中時'))),
                    ButtonSegment(value: 'all', label: Text(tr('全部'))),
                    ButtonSegment(value: 'none', label: Text(tr('不顯示'))),
                  ],
                  selected: {store.getS('navLabels').isEmpty ? 'all' : store.getS('navLabels')},
                  onSelectionChanged: (v) => store.set('navLabels', v.first),
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                itemCount: order.length,
                onReorder: (from, to) {
                  if (to > from) to--;
                  final list = [...order];
                  list.insert(to, list.removeAt(from));
                  store.set('tabOrder', list);
                },
                itemBuilder: (_, k) {
                  final i = order[k];
                  final (icon, _, name) = navTabs[i];
                  final on = tabRequired(i) || !hidden.contains(i);
                  return ListTile(
                    key: ValueKey('tab$i'),
                    leading: Icon(icon, color: on ? null : cs.outline),
                    title: Text(tr(name), style: TextStyle(color: on ? null : cs.outline)),
                    subtitle: tabRequired(i) ? Text(tr('一定會顯示')) : null,
                    trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                      Switch(
                        value: on,
                        onChanged: tabRequired(i)
                            ? null
                            : (v) {
                                final h = {...hidden};
                                v ? h.remove(i) : h.add(i);
                                store.set('hiddenTabs', h.toList()..sort());
                              },
                      ),
                      ReorderableDragStartListener(index: k, child: const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle))),
                    ]),
                  );
                },
              ),
            ),
          ]),
        );
      },
    );
  }
}
