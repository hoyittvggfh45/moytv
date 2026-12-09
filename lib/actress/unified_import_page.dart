import 'package:flutter/material.dart';

import 'actress_neon.dart';

/// 统一导入口的选文件页（2026-11-28 统一导入口批）：数据库
/// 管理页唯一的导入入口点开就是这一页——列 MYTV/db 里全部
/// 可导文件（名字＋大小），点哪份导哪份，导哪种库由软件按
/// 内容自动认（见 services/unified_import.dart），用户不用
/// 选、也不用分清这是哪个库。
///
/// 页尾一行次要入口「选择其他文件」：文件不在 MYTV/db 里时
/// 从这里走系统选择器。导入加固批（2026-12-01）后选择器走
/// SAF 原生流式拷贝，大文件也不整份进内存（旧 file_selector
/// 口径「只适合小文件」作废）。点它时本页以 [pickOtherFile]
/// 作为结果返回，调用方据此走 SAF 流程。
class UnifiedImportListPage extends StatelessWidget {
  const UnifiedImportListPage({super.key, required this.files});

  /// MYTV/db 候选文件（名字＋真实路径＋大小），调用方已按名
  /// 排序；可为空（目录里没文件时只剩页尾次要入口）。
  final List<({String name, String path, int sizeBytes})> files;

  /// 「选择其他文件」行的返回标记（与文件记录区分）。
  static const pickOtherFile = '__pick_other_file__';

  @override
  Widget build(BuildContext context) {
    // 懒构建（导入加固批）：行 = 头文案 + 文件行（或空态行）
    // + 页尾入口，文件再多也不一口气全建。
    final itemCount = files.isEmpty ? 3 : files.length + 2;
    return Scaffold(
      backgroundColor: Neon.bg,
      appBar: AppBar(
        backgroundColor: Neon.bg,
        foregroundColor: Neon.text,
        title: const Text('导入数据库', style: TextStyle(fontSize: 17)),
      ),
      body: SafeArea(
        child: ListView.builder(
          key: const ValueKey('unified-import-list'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          itemCount: itemCount,
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  '下面是 MYTV/db 里的文件，点哪份就导哪份。'
                  '不用分清是哪个库——软件会按文件内容自动认出是'
                  '站点库、女优库、磁力库还是三库合并文件，'
                  '认不出的会当场告诉你、不会乱导。',
                  style: TextStyle(color: Neon.textDim, fontSize: 12.5),
                ),
              );
            }
            if (index == itemCount - 1) {
              return Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Material(
                  color: Neon.surface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: Neon.violet.withValues(alpha: .3)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    key: const ValueKey('unified-import-pick-other'),
                    leading: Icon(
                      Icons.file_upload_rounded,
                      color: Neon.textDim,
                      size: 20,
                    ),
                    title: Text(
                      '选择其他文件',
                      style: TextStyle(color: Neon.text, fontSize: 13.5),
                    ),
                    subtitle: Text(
                      '文件不在 MYTV/db 里时从这里选（流式读取，大文件也可以）',
                      style: TextStyle(color: Neon.textFaint, fontSize: 11.5),
                    ),
                    onTap: () => Navigator.of(context).pop(pickOtherFile),
                  ),
                ),
              );
            }
            if (files.isEmpty) {
              return Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'MYTV/db 里暂时没有可导入的文件（.db、.sql 或 .sql.gz）。'
                  '先把文件放进 MYTV/db 再回来，或者用下面「选择其他文件」。'
                  '文件明明在 MYTV/db 里却看不到时，多半是还没给读取权限：'
                  '回数据库管理页外置库区点「开启所有文件访问权限」，'
                  '或用同区的「授权文件夹读取」授权后，再回来这里。',
                  key: ValueKey('unified-import-empty'),
                  style: TextStyle(color: Neon.textDim, fontSize: 12.5),
                ),
              );
            }
            final file = files[index - 1];
            return Padding(
              key: ValueKey('unified-import-file-${file.name}'),
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: Neon.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: Neon.violet.withValues(alpha: .45)),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: Icon(
                    Icons.storage_rounded,
                    color: Neon.textDim,
                    size: 20,
                  ),
                  title: Text(
                    file.name,
                    style: TextStyle(color: Neon.text, fontSize: 13.5),
                  ),
                  subtitle: Text(
                    formatUnifiedImportSize(file.sizeBytes),
                    style: TextStyle(color: Neon.textFaint, fontSize: 11.5),
                  ),
                  trailing: Icon(
                    Icons.chevron_right,
                    color: Neon.textDim,
                    size: 20,
                  ),
                  onTap: () => Navigator.of(context).pop(file),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 文件大小中文格式（与管理页同款口径）。
String formatUnifiedImportSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
