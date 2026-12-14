import 'package:flutter/material.dart';

import '../engine/cookie_store.dart';

/// Cookie 管理：檢視、手動貼上、刪除各網域的 Cookie。
class CookiePage extends StatefulWidget {
  const CookiePage({super.key});

  @override
  State<CookiePage> createState() => _CookiePageState();
}

class _CookiePageState extends State<CookiePage> {
  final store = CookieStore.instance;

  @override
  Widget build(BuildContext context) {
    final domains = store.domains;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cookie 管理'),
        actions: [
          IconButton(
            tooltip: '新增',
            icon: const Icon(Icons.add),
            onPressed: () => editCookieDialog(context, '').then((_) => setState(() {})),
          ),
          IconButton(
            tooltip: '全部清除',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: domains.isEmpty
                ? null
                : () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (c) => AlertDialog(
                        title: const Text('清除所有 Cookie？'),
                        content: const Text('所有書源的登入狀態都會消失。'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
                          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('清除')),
                        ],
                      ),
                    );
                    if (ok == true) setState(store.clear);
                  },
          ),
        ],
      ),
      body: domains.isEmpty
          ? const Center(child: Text('目前沒有保存任何 Cookie'))
          : ListView.separated(
              itemCount: domains.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final d = domains[i];
                final c = store.getCookie(d);
                return ListTile(
                  title: Text(d),
                  subtitle: Text(c, maxLines: 2, overflow: TextOverflow.ellipsis),
                  onTap: () => editCookieDialog(context, d).then((_) => setState(() {})),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => setState(() => store.removeCookie(d)),
                  ),
                );
              },
            ),
    );
  }
}

/// 編輯某個網域的 Cookie；[url] 為空時讓使用者輸入網域。
Future<void> editCookieDialog(BuildContext context, String url) async {
  final store = CookieStore.instance;
  final domainCtrl = TextEditingController(text: url.isEmpty ? '' : CookieStore.domainOf(url));
  final cookieCtrl = TextEditingController(text: url.isEmpty ? '' : store.getCookie(url));
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('編輯 Cookie'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: domainCtrl,
            readOnly: url.isNotEmpty,
            decoration: const InputDecoration(labelText: '網址或網域', hintText: 'example.com'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: cookieCtrl,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(
              labelText: 'Cookie',
              hintText: 'name=value; name2=value2\n（可從電腦瀏覽器的開發者工具複製）',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('儲存')),
      ],
    ),
  );
  if (ok == true && domainCtrl.text.trim().isNotEmpty) {
    store.replaceCookie(domainCtrl.text.trim(), cookieCtrl.text.trim());
  }
}
