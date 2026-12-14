import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/js_engine.dart';
import '../models/book_source.dart';
import '../store.dart';
import 'cookie_page.dart';
import 'login_page.dart';

class SourcesPage extends StatelessWidget {
  const SourcesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = AppStore.instance;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text('書源（${store.sources.where((s) => s.enabled).length}/${store.sources.length}）'),
          actions: [
            IconButton(
              tooltip: '從剪貼簿匯入',
              icon: const Icon(Icons.content_paste),
              onPressed: () async {
                final data = await Clipboard.getData('text/plain');
                if (context.mounted) await _import(context, data?.text ?? '');
              },
            ),
            IconButton(
              tooltip: '從網址匯入',
              icon: const Icon(Icons.link),
              onPressed: () => _importDialog(context),
            ),
            PopupMenuButton<String>(
              onSelected: (v) async {
                if (v == 'all') {
                  for (final s in store.sources) {
                    s.enabled = true;
                  }
                } else if (v == 'none') {
                  for (final s in store.sources) {
                    s.enabled = false;
                  }
                } else if (v == 'clear') {
                  store.sources.clear();
                } else if (v == 'cookie') {
                  if (context.mounted) {
                    Navigator.push(context, MaterialPageRoute(builder: (_) => const CookiePage()));
                  }
                  return;
                } else if (v == 'log') {
                  if (context.mounted) _showLogs(context);
                  return;
                }
                await store.saveSources();
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'all', child: Text('全部啟用')),
                PopupMenuItem(value: 'none', child: Text('全部停用')),
                PopupMenuItem(value: 'clear', child: Text('清空書源')),
                PopupMenuDivider(),
                PopupMenuItem(value: 'cookie', child: Text('Cookie 管理')),
                PopupMenuItem(value: 'log', child: Text('JS 除錯日誌')),
              ],
            ),
          ],
        ),
        body: store.sources.isEmpty
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('還沒有書源。\n點右上角從網址或剪貼簿匯入 Legado 書源 JSON。',
                      textAlign: TextAlign.center),
                ),
              )
            : ListView.builder(
                itemCount: store.sources.length,
                itemBuilder: (context, i) {
                  final s = store.sources[i];
                  return Dismissible(
                    key: ValueKey(s.url),
                    direction: DismissDirection.endToStart,
                    background: Container(
                      color: Colors.red,
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 20),
                      child: const Icon(Icons.delete, color: Colors.white),
                    ),
                    onDismissed: (_) {
                      store.sources.removeAt(i);
                      store.saveSources();
                    },
                    child: ListTile(
                      title: Text(s.name.isEmpty ? s.url : s.name),
                      subtitle: Text(
                        [
                          if (s.group.isNotEmpty) s.group,
                          s.url,
                          if (LoginPage.loginUrlOf(s) != null) '需登入',
                          if (s.type != 0) '（非文字書源，暫不支援）',
                        ].join('  ·  '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Switch(
                        value: s.enabled,
                        onChanged: (v) {
                          s.enabled = v;
                          store.saveSources();
                        },
                      ),
                      onTap: () => _sourceMenu(context, s),
                      onLongPress: () => _sourceMenu(context, s),
                    ),
                  );
                },
              ),
      ),
    );
  }

  Future<void> _importDialog(BuildContext context) async {
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('匯入書源'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(hintText: '書源網址，或直接貼上 JSON'),
          maxLines: 4,
          minLines: 1,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: const Text('匯入')),
        ],
      ),
    );
    if (text != null && context.mounted) await _import(context, text);
  }

  Future<void> _import(BuildContext context, String text) async {
    final messenger = ScaffoldMessenger.of(context);
    if (text.trim().isEmpty) {
      messenger.showSnackBar(const SnackBar(content: Text('內容是空的')));
      return;
    }
    try {
      final n = await AppStore.instance.importSources(text);
      messenger.showSnackBar(SnackBar(content: Text('匯入 $n 個書源')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('匯入失敗：$e')));
    }
  }

  void _sourceMenu(BuildContext context, BookSource s) {
    final loginUrl = LoginPage.loginUrlOf(s);
    showModalBottomSheet(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(s.name), subtitle: Text(s.url)),
            if (loginUrl != null)
              ListTile(
                leading: const Icon(Icons.login),
                title: const Text('網頁登入'),
                subtitle: LoginPage.supported ? null : const Text('此平台不支援內嵌網頁，請改用「編輯 Cookie」貼上'),
                enabled: LoginPage.supported,
                onTap: () {
                  Navigator.pop(c);
                  Navigator.push(context, MaterialPageRoute(builder: (_) => LoginPage(source: s)));
                },
              ),
            ListTile(
              leading: const Icon(Icons.cookie_outlined),
              title: const Text('編輯 Cookie'),
              onTap: () {
                Navigator.pop(c);
                editCookieDialog(context, s.url);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('刪除書源'),
              onTap: () {
                Navigator.pop(c);
                AppStore.instance.sources.removeWhere((e) => e.url == s.url);
                AppStore.instance.saveSources();
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showLogs(BuildContext context) {
    final logs = JsEngine.instance.logs.reversed.toList();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.7,
        child: logs.isEmpty
            ? const Center(child: Text('沒有日誌'))
            : ListView.separated(
                padding: const EdgeInsets.all(12),
                itemCount: logs.length,
                separatorBuilder: (_, __) => const Divider(),
                itemBuilder: (_, i) => SelectableText(logs[i], style: const TextStyle(fontSize: 12)),
              ),
      ),
    );
  }
}
