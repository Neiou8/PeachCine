import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:peachcine/data/models.dart';
import 'package:peachcine/features/common.dart';
import 'package:peachcine/theme/peach_theme.dart';

void main() {
  test('theme mode codec supports system, light, and dark modes', () {
    expect(parseThemeMode(null), ThemeMode.system);
    expect(parseThemeMode('system'), ThemeMode.system);
    expect(parseThemeMode('light'), ThemeMode.light);
    expect(parseThemeMode('dark'), ThemeMode.dark);
    expect(encodeThemeMode(ThemeMode.system), 'system');
    expect(encodeThemeMode(ThemeMode.light), 'light');
    expect(encodeThemeMode(ThemeMode.dark), 'dark');
  });

  testWidgets('PeachTheme light and dark render AssetCard without overflow', (
    tester,
  ) async {
    for (final theme in [PeachTheme.light, PeachTheme.dark]) {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: theme,
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(
                  size: Size(360, 640),
                  textScaler: TextScaler.linear(1.5),
                ),
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.all(16),
                      sliver: SliverLayoutBuilder(
                        builder: (context, constraints) => SliverGrid(
                          gridDelegate: responsiveGrid(
                            context,
                            constraints.crossAxisExtent,
                          ),
                          delegate: SliverChildListDelegate(const [
                            AssetCard(
                              Asset(
                                id: 9,
                                name: '夜间模式与日间模式长标题卡片溢出与对比度验证测试作品名称',
                                code: 'PEACH-009',
                                duration: 3665,
                              ),
                            ),
                          ]),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets(
    'PeachMetaChip wraps long series names without horizontal overflow',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      await tester.pumpWidget(
        MaterialApp(
          theme: PeachTheme.light,
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  PeachMetaChip('TEST-876', highlighted: true),
                  PeachMetaChip(
                    '超长系列名称测试文本用于验证在三百六十逻辑像素窄屏和较大字体下不会触发右侧溢出告警',
                    icon: Icons.tag_rounded,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.binding.setSurfaceSize(null);
    },
  );

  test('formatByteSize formats human readable cache sizes', () {
    expect(formatByteSize(0), '0 B');
    expect(formatByteSize(512), '512 B');
    expect(formatByteSize(1536), '1.5 KB');
    expect(formatByteSize(2 * 1024 * 1024 + 512 * 1024), '2.5 MB');
  });
}
