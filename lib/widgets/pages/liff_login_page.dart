import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cocoa_supply/services/role_registration.dart';
import 'package:cocoa_supply/bloc/login/liff_login_bloc.dart';
import 'package:cocoa_supply/bloc/login/liff_login_event.dart';
import 'package:cocoa_supply/bloc/login/liff_login_state.dart';
import 'package:cocoa_supply/route.dart';
import 'package:cocoa_supply/widgets/components/form_input.dart';
import 'package:cocoa_supply/theme/app_colors.dart';
import 'package:cocoa_supply/widgets/components/app_snackbar.dart';

/// หน้าเชื่อมบัญชีเดิมกับ LINE ผ่าน LIFF — เข้าถึงได้ทาง route '/liff-link' เท่านั้น
/// (ตั้งเป็น LIFF Endpoint URL ใน LINE Developers Console)
/// ต่างจาก LoginPage ตรงที่ต้องเรียก liff.init() ก่อน ซึ่งหน้า web ปกติเรียกไม่ได้/ไม่ควรเรียก
class LiffLinkPage extends StatefulWidget {
  /// true = มาจาก flow "ยังไม่มีบัญชีผู้ใช้" ที่เพิ่งสมัครสมาชิกเสร็จ (UserRegisterPage)
  /// ข้ามหน้า landing ไปฟอร์ม login/link ตรงๆ เลย — สิ่งที่เกิดขึ้นหลัง login/link
  /// สำเร็จ (ไปกรอกโปรไฟล์ต่อ หรือไปหน้าสำเร็จเลย) เหมือนกันทั้งสอง flow เพราะ
  /// เช็คจาก has_profile ที่ backend ส่งกลับมา ไม่ได้แยกตาม flag นี้ (ดู listener
  /// ใน build() ด้านล่าง)
  final bool postRegistration;

  /// The account just created (postRegistration): it is linked with LINE
  /// without asking for the phone and password again. Should the link fail,
  /// the form shows with these filled in.
  final String? username;
  final String? password;

  const LiffLinkPage({
    super.key,
    this.postRegistration = false,
    this.username,
    this.password,
  });

  @override
  State<LiffLinkPage> createState() => _LiffLinkPageState();
}

class _LiffLinkPageState extends State<LiffLinkPage> {
  final _formKey = GlobalKey<FormState>();
  final TextEditingController _usernameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _isPasswordVisible = false;
  bool _autoSubmitted = false;

  final Color primaryColor = AppColors.primary;

  @override
  void initState() {
    super.initState();
    _usernameController.text = widget.username ?? '';
    _passwordController.text = widget.password ?? '';
    // postRegistration: liff.init() วิ่งไปแล้วครั้งแรกที่เข้าหน้านี้ตอนต้น session
    // (LiffLoginBloc เป็น instance เดียวทั้งแอป ไม่ได้ผูกกับ widget นี้) ข้ามหน้า
    // landing ไปเรียก LiffHasAccountPressed ตรงๆ เพื่อขอ idToken + โชว์ฟอร์ม login เลย
    context.read<LiffLoginBloc>().add(
          widget.postRegistration ? LiffHasAccountPressed() : LiffInitRequested(),
        );
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _onSubmit() {
    if (_usernameController.text.isEmpty || _passwordController.text.isEmpty) {
      AppSnackBar.show(context, 'กรุณากรอกข้อมูลให้ครบถ้วน', type: AppSnackBarType.error);
      return;
    }
    context.read<LiffLoginBloc>().add(
          LiffLoginSubmitted(
            username: _usernameController.text,
            password: _passwordController.text,
          ),
        );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.surface,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 100),
              BlocBuilder<LiffLoginBloc, LiffLoginState>(
                builder: (context, state) {
                  final title = state is LiffLanding
                      ? 'ยินดีต้อนรับ'
                      : 'เชื่อมบัญชีเดิมกับ LINE';
                  return Text(
                    title,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: Colors.black87),
                  );
                },
              ),
              const SizedBox(height: 32),
              BlocConsumer<LiffLoginBloc, LiffLoginState>(
                listener: (context, state) {
                  if (state is LiffReady && widget.password != null && !_autoSubmitted) {
                    _autoSubmitted = true;
                    _onSubmit();
                  }
                  if (state is LiffLoginFailure) {
                    AppSnackBar.show(context, state.error, type: AppSnackBarType.error);
                  }
                  if (state is LiffLoginSuccess) {
                    // ตรรกะเดียวกันทั้งสองทาง ("มีบัญชีผู้ใช้แล้ว" กดตรงๆ หรือ
                    // เพิ่งสมัครสมาชิกใหม่มา) — เช็ค has_profile จาก backend
                    // (เหมือน next_page ของ Login ปกติ) ว่ามีโปรไฟล์ (role)
                    // แล้วหรือยัง ยังไม่มีให้ไปกรอกที่ RegisterRolePage ก่อน
                    // มีแล้วไปหน้า "เชื่อมบัญชีสำเร็จ" ได้เลย (ปิดหน้าต่างเอง)
                    Future.delayed(const Duration(milliseconds: 800), () {
                      if (!context.mounted) return;
                      // After signing up, the first link page is still open
                      // underneath and hears this too; only the one on top
                      // moves on, or the next page would open twice.
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      if (state.hasProfile) {
                        Navigator.of(context).pushNamedAndRemoveUntil(
                          AppRoute.liffLoginSuccess,
                          (route) => false,
                        );
                      } else {
                        Navigator.of(context).pushNamedAndRemoveUntil(
                          AppRoute.roleRegister,
                          (route) => false,
                          arguments: {
                            'fromLiff': true,
                            // The phone number they signed in with.
                            'prefill': signUpPrefill(_usernameController.text),
                          },
                        );
                      }
                    });
                  }
                },
                builder: (context, state) {
                  if (state is LiffLoginInitial || state is LiffInitializing) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 40),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }

                  if (state is LiffLanding) {
                    return _buildLanding(context);
                  }

                  if (state is LiffLoginSuccess) {
                    return _buildSuccess(state);
                  }

                  // LiffLoginFailure ที่ไม่มี idToken เลย = liff.init() ล้มเหลวเอง
                  // (เช่น scope openid ไม่ครบ, LIFF_ID ผิด) ไม่มี idToken ให้กรอก
                  // ฟอร์มไปส่งต่อได้เลย ต้องโชว์ error แทนฟอร์ม ไม่ใช่ปล่อยให้
                  // กรอกแล้วไปพังตอน submit แบบงงๆ
                  if (state is LiffLoginFailure && state.idToken == null) {
                    return _buildInitError(state);
                  }

                  // LiffReady / LiffLoginLoading / LiffLoginFailure ที่มี idToken
                  // (submit ไม่ผ่านแต่เคยได้ idToken มาแล้ว) — โชว์ฟอร์ม
                  final isLoading = state is LiffLoginLoading;
                  return Form(
                    key: _formKey,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FormInput(
                          label: 'เบอร์มือถือหรืออีเมล',
                          controller: _usernameController,
                        ),
                        FormInput(
                          label: 'รหัสผ่าน',
                          controller: _passwordController,
                          isPassword: !_isPasswordVisible,
                          suffixIcon: IconButton(
                            icon: Icon(
                              _isPasswordVisible ? Icons.visibility : Icons.visibility_off,
                            ),
                            onPressed: () => setState(
                              () => _isPasswordVisible = !_isPasswordVisible,
                            ),
                          ),
                        ),
                        const SizedBox(height: 24),
                        ElevatedButton(
                          onPressed: isLoading ? null : _onSubmit,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: primaryColor,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: isLoading
                              ? const SizedBox(
                                  height: 20,
                                  width: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(
                                  'เชื่อมบัญชีกับ LINE',
                                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.white),
                                ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // เดิมตั้งใจใช้ liffOpenWindow() สลับไป browser ปกตินอก LIFF แต่ทดสอบบนเครื่องจริง
  // (Android, isInClient=true) แล้วพบว่า liff.openWindow() ทั้ง external:true และ
  // false return โดยไม่ throw แต่ไม่ทำอะไรจริงเลย (native bridge เงียบ ไม่รองรับบน
  // LINE version/Android build นี้) — เปลี่ยนมา navigate แบบ in-app ภายใน LIFF
  // webview เดิมแทน ซึ่งไม่ต้องพึ่ง native bridge ใดๆ เลยจึงชัวร์กว่า ปลอดภัยเพราะ
  // UserRegisterPage/RegisterRolePage ในสเต็ปนี้ไม่มี MapLibre/file upload
  void _onNoAccountPressed(BuildContext context) {
    Navigator.of(context).pushNamed(
      AppRoute.userRegister,
      arguments: {'fromLiff': true},
    );
  }

  Widget _buildLanding(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'ท่านมีบัญชีผู้ใช้อยู่แล้วหรือไม่',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 32),
        ElevatedButton.icon(
          onPressed: () =>
              context.read<LiffLoginBloc>().add(LiffHasAccountPressed()),
          icon: const Icon(Icons.login_rounded, color: Colors.white, size: 22),
          label: Text(
            'มีบัญชีผู้ใช้แล้ว',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          style: ElevatedButton.styleFrom(
            backgroundColor: primaryColor,
            elevation: 0,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
        ),
        const SizedBox(height: 16),
        OutlinedButton(
          onPressed: () => _onNoAccountPressed(context),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
            side: BorderSide(color: Colors.grey.shade300),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            backgroundColor: Colors.white,
          ),
          child: Text(
            'ยังไม่มีบัญชีผู้ใช้',
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.black87, fontWeight: FontWeight.w500),
          ),
        ),
      ],
    );
  }

  Widget _buildInitError(LiffLoginFailure state) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '❌ เชื่อมต่อกับ LINE ไม่สำเร็จ',
            style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Colors.red.shade900),
          ),
          const SizedBox(height: 8),
          Text(state.error, style: TextStyle(color: Colors.red.shade900)),
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: () => context.read<LiffLoginBloc>().add(
                  widget.postRegistration ? LiffHasAccountPressed() : LiffInitRequested(),
                ),
            child: const Text('ลองใหม่อีกครั้ง'),
          ),
        ],
      ),
    );
  }

  Widget _buildSuccess(LiffLoginSuccess state) {
    // สถานะเปลี่ยนผ่านสั้นๆ ก่อนพาไปหน้าถัดไป (ดู listener ใน build() ด้านบน
    // ที่ตัดสินใจว่าจะไป RegisterRolePage หรือหน้า "เชื่อมบัญชีสำเร็จ" ต่อ)
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 32, horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.green.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.green.shade200),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.check_circle, color: Colors.green.shade600, size: 48),
          const SizedBox(height: 12),
          Text(
            'ทำการผูกบัญชี Line สำเร็จ',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
          ),
        ],
      ),
    );
  }
}
