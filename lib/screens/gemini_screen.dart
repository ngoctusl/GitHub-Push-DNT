import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/build_monitor_manager.dart';
import '../services/native_bridge_service.dart';

class GeminiScreen extends StatefulWidget {
  final BuildMonitorManager monitor;
  final NativeBridgeService nativeBridge;

  const GeminiScreen({
    super.key,
    required this.monitor,
    required this.nativeBridge,
  });

  @override
  State<GeminiScreen> createState() => _GeminiScreenState();
}

class _GeminiScreenState extends State<GeminiScreen> {
  String _selectedRepo = '';

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.monitor,
      builder: (context, _) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        final configuredRepos = widget.monitor.configuredGeminiRepos;
        final autoFix = widget.monitor.autoFixWithGemini;

        return Column(
          children: [
            Container(
              padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9),
                border: Border(
                  bottom: BorderSide(
                    color: isDark ? const Color(0xFF334155) : const Color(0xFFCBD5E1),
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SizedBox(
                        width: 24,
                        height: 24,
                        child: Checkbox(
                          value: autoFix,
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          onChanged: (val) async {
                            await widget.monitor.setAutoFixWithGemini(val == true);
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: InkWell(
                          onTap: () async {
                            await widget.monitor.setAutoFixWithGemini(!autoFix);
                          },
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Tự gửi lỗi & tải ZIP mới',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                autoFix
                                    ? 'Bật • Tự gửi log lỗi vào đúng khung chat (tối đa 2 lần/lỗi)'
                                    : 'Tắt • Chỉ gửi khi bạn bấm nút trên thẻ lỗi',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: autoFix
                                      ? const Color(0xFF22C55E)
                                      : Theme.of(context).colorScheme.outline,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Tải lại trang Gemini',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.refresh_rounded, size: 20),
                        onPressed: () => widget.nativeBridge.reloadGeminiTab(),
                      ),
                      IconButton(
                        tooltip: 'Mở bằng Chrome (dự phòng)',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.open_in_new_rounded, size: 19),
                        onPressed: () async {
                          final current = await widget.nativeBridge.getGeminiTabUrl();
                          await widget.nativeBridge.openExternalUrl(
                            (current != null && current.isNotEmpty)
                                ? current
                                : 'https://gemini.google.com/app',
                          );
                        },
                      ),
                    ],
                  ),
                  if (configuredRepos.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 30,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: configuredRepos.length + 1,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (context, index) {
                          if (index == 0) {
                            return ActionChip(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                              label: const Text('Trang chủ', style: TextStyle(fontSize: 11.5)),
                              onPressed: () {
                                setState(() => _selectedRepo = '');
                                widget.nativeBridge.loadGeminiTabUrl('https://gemini.google.com/app');
                              },
                            );
                          }
                          final repoFull = configuredRepos[index - 1];
                          final name = widget.monitor.displayNameFor(repoFull);
                          final url = widget.monitor.geminiChatUrlFor(repoFull) ?? '';
                          final active = _selectedRepo == repoFull;
                          return ChoiceChip(
                            selected: active,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            label: Text(name, style: const TextStyle(fontSize: 11.5)),
                            onSelected: (_) {
                              setState(() => _selectedRepo = repoFull);
                              if (url.isNotEmpty) {
                                widget.nativeBridge.loadGeminiTabUrl(url);
                              }
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const Expanded(
              child: AndroidView(
                viewType: 'com.dnt.github_push_dnt/gemini_webview',
                creationParams: <String, dynamic>{
                  'url': 'https://gemini.google.com/app',
                },
                creationParamsCodec: StandardMessageCodec(),
              ),
            ),
          ],
        );
      },
    );
  }
}
