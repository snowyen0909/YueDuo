import 'dart:async';

import 'package:flutter/material.dart';

import '../engine/web_book.dart';
import '../models/book.dart';
import '../store.dart';
import 'book_detail_page.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _ctrl = TextEditingController();
  final _results = <Book>[];
  final _errors = <String, String>{};
  int _done = 0;
  int _total = 0;
  int _searchId = 0;

  Future<void> _search() async {
    final key = _ctrl.text.trim();
    if (key.isEmpty) return;
    final id = ++_searchId;
    final sources =
        AppStore.instance.sources.where((s) => s.enabled && s.type == 0 && s.searchUrl.isNotEmpty).toList();
    setState(() {
      _results.clear();
      _errors.clear();
      _done = 0;
      _total = sources.length;
    });
    // 一次最多 8 個書源同時搜尋
    var next = 0;
    Future<void> worker() async {
      while (next < sources.length && id == _searchId) {
        final s = sources[next++];
        try {
          final list = await WebBook(s).search(key);
          if (id != _searchId || !mounted) return;
          setState(() => _results.addAll(list.where((b) => b.name.contains(key) || b.author.contains(key))));
        } catch (e) {
          _errors[s.name] = '$e';
        }
        if (id == _searchId && mounted) setState(() => _done++);
      }
    }

    await Future.wait(List.generate(8, (_) => worker()));
  }

  @override
  Widget build(BuildContext context) {
    final searching = _total > 0 && _done < _total;
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _ctrl,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _search(),
          decoration: const InputDecoration(hintText: '書名或作者', border: InputBorder.none),
        ),
        actions: [IconButton(icon: const Icon(Icons.search), onPressed: _search)],
        bottom: searching
            ? PreferredSize(
                preferredSize: const Size.fromHeight(4),
                child: LinearProgressIndicator(value: _total == 0 ? null : _done / _total),
              )
            : null,
      ),
      body: Column(
        children: [
          if (_total > 0)
            ListTile(
              dense: true,
              title: Text('$_done/$_total 個書源，找到 ${_results.length} 筆'),
              trailing: _errors.isEmpty
                  ? null
                  : TextButton(
                      onPressed: () => _showErrors(context),
                      child: Text('${_errors.length} 個失敗'),
                    ),
            ),
          Expanded(
            child: ListView.separated(
              itemCount: _results.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final b = _results[i];
                return ListTile(
                  leading: _Cover(b.coverUrl),
                  title: Text(b.name),
                  subtitle: Text(
                    [b.author, b.originName, if (b.lastChapter.isNotEmpty) '最新：${b.lastChapter}']
                        .where((s) => s.isNotEmpty)
                        .join('  ·  '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => BookDetailPage(book: b)),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _showErrors(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (_) => ListView(
        children: _errors.entries
            .map((e) => ListTile(title: Text(e.key), subtitle: Text(e.value, maxLines: 3)))
            .toList(),
      ),
    );
  }
}

class _Cover extends StatelessWidget {
  final String url;
  const _Cover(this.url);

  @override
  Widget build(BuildContext context) {
    const size = Size(40, 56);
    final placeholder = Container(
      width: size.width,
      height: size.height,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Icon(Icons.book, size: 20),
    );
    if (!url.startsWith('http')) return placeholder;
    return Image.network(
      url,
      width: size.width,
      height: size.height,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => placeholder,
    );
  }
}
