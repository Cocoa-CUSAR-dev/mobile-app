import 'package:flutter/material.dart';
import 'package:cocoa_supply/services/liff_api.dart';
import 'package:cocoa_supply/services/liff_service.dart';
import 'package:cocoa_supply/widgets/components/simple_scaffold.dart';

/// "Login success Page" ปลายทางร่วมของทุก flow ใน LiffLinkPage หลัง login/link
/// สำเร็จ + มีโปรไฟล์ (role) ครบแล้ว ไม่ว่าจะมาจากทางไหน — เดิมมีบัญชี+มีโปรไฟล์
/// อยู่แล้ว (ตรงมาเลย), เดิมมีบัญชีแต่ยังไม่มีโปรไฟล์ (ผ่าน RegisterRolePage มา),
/// หรือเพิ่งสมัครสมาชิกใหม่ (ผ่าน RegisterRolePage มาเช่นกัน เพราะบัญชีใหม่ไม่มี
/// โปรไฟล์แน่นอน) — ปิดหน้าต่าง LIFF กลับไปที่ช่องแชท LINE ให้เอง
class LiffLoginSuccessPage extends StatefulWidget {
  const LiffLoginSuccessPage({super.key});

  @override
  State<LiffLoginSuccessPage> createState() => _LiffLoginSuccessPageState();
}

class _LiffLoginSuccessPageState extends State<LiffLoginSuccessPage> {
  @override
  void initState() {
    super.initState();
    // Opened from a chat link: not a LIFF window, so it can't close itself.
    if (chatLinkToken != null) return;
    Future.delayed(const Duration(seconds: 3), () {
      liffCloseWindow();
    });
  }

  @override
  Widget build(BuildContext context) {
    return SimpleScaffold(
      title: '',
      showBackButton: false,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.check_circle, color: Colors.green.shade600, size: 64),
              const SizedBox(height: 16),
              Text(
                'เชื่อมบัญชี LINE สำเร็จ!',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                chatLinkToken != null
                    ? 'พร้อมใช้งานแล้ว ปิดหน้านี้ กลับไปที่แชท LINE แล้วพิมพ์ "เริ่ม" ได้เลย'
                    : 'พร้อมใช้งานแล้ว กำลังปิดหน้าต่างนี้...',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.black54),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
