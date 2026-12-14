import 'package:flutter/material.dart';

import 'pages/bookshelf_page.dart';
import 'pages/search_page.dart';
import 'pages/sources_page.dart';
import 'store.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppStore.instance.load();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '閱讀',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: const Color(0xFF8B5E34), useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF8B5E34),
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: const [BookshelfPage(), SearchPage(), SourcesPage()],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.menu_book_outlined), label: '書架'),
          NavigationDestination(icon: Icon(Icons.search), label: '搜尋'),
          NavigationDestination(icon: Icon(Icons.source_outlined), label: '書源'),
        ],
      ),
    );
  }
}
