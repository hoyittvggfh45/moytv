// 演员库移植垫片：红果登录页用魔蚁宿主原件，仓储/账号
// store 在本页装配（与设置页入口同口径）。

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core_bridge.dart' show NativeRepository;
import '../hongguo_account_store.dart';
import '../hongguo_login_page.dart' as host;

class HongguoLoginPage extends StatefulWidget {
  const HongguoLoginPage({super.key});

  @override
  State<HongguoLoginPage> createState() => _HongguoLoginPageState();
}

class _HongguoLoginPageState extends State<HongguoLoginPage> {
  late final _repository = NativeRepository();
  HongguoAccountStore? _store;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _store =
          HongguoAccountStore.current ??
          HongguoAccountStore(repository: _repository, preferences: prefs);
    });
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    if (store == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return host.HongguoLoginPage(repository: _repository, accountStore: store);
  }
}
