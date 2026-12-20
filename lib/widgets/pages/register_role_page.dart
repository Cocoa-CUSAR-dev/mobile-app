import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:cocoa_supply/bloc/dynamic/dynamic.dart';
import 'package:cocoa_supply/route.dart';
import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:cocoa_supply/config/roles.dart';
import 'package:cocoa_supply/services/role_profile_payload.dart';
import 'package:cocoa_supply/services/role_registration.dart';
import 'package:cocoa_supply/services/flow.dart';
import 'package:cocoa_supply/services/service_provider.dart';
import 'package:cocoa_supply/services/tour_controller.dart';
import 'package:cocoa_supply/widgets/components/tour_step.dart';
import 'package:cocoa_supply/widgets/components/simple_scaffold.dart';
import 'package:cocoa_supply/widgets/components/form_helper.dart';
import 'package:cocoa_supply/widgets/components/form_input.dart';
import 'package:cocoa_supply/theme/app_colors.dart';
import 'package:cocoa_supply/widgets/components/app_snackbar.dart';
import 'package:cocoa_supply/services/dynamic_api_service.dart';

/// Pick one or more roles and fill in their profiles: right after sign-up,
/// or later from the profile sheet to add another role. With [editRole] it
/// edits that role's profile instead (PATCH /me/profiles/{role}).
///
/// The shared fields (name, phone, address) are asked once for every picked
/// role; a role's own fields only when it is picked (see role_registration).
/// Before saving, a review page shows every answer with "แก้ไข" back to its
/// page (docs-and-plan#320).
/// Each role is then saved with its own POST /me/roles/{role}; if one fails
/// the others stay saved and "ลองอีกครั้ง" retries only the failed ones.
class RegisterRolePage extends StatefulWidget {
  /// true = มาจาก flow "ยังไม่มีบัญชีผู้ใช้" บนหน้า LIFF landing (สมัคร + เชื่อม
  /// บัญชี LINE ไปแล้วผ่าน LiffLinkPage) — ลงทะเบียนโปรไฟล์เสร็จให้ไปหน้า
  /// "สมัครสำเร็จ" (ปิด LIFF webview) แทนหน้า home ปกติ
  final bool fromLiff;

  /// Roles the person already holds. Non-empty means "add a role" from the
  /// profile sheet: those roles can't be picked again, and Back leaves.
  final Set<String> ownedRoles;

  /// Answers to start with (registrationPrefill of the person's profiles).
  final Map<String, String> prefill;

  /// Edit this role's profile: no role picking, the form starts filled with
  /// [prefill], and saving changes it. Pops `true` once saved.
  final String? editRole;

  const RegisterRolePage({
    super.key,
    this.fromLiff = false,
    this.ownedRoles = const {},
    this.prefill = const {},
    this.editRole,
  });

  @override
  State<RegisterRolePage> createState() => _RegisterRolePageState();
}

class _RegisterRolePageState extends State<RegisterRolePage> {
  final _formKey = GlobalKey<FormState>();
  final Set<String> _pickedRoles = {};
  bool _choosingRoles = true;
  bool _isLoading = false;

  int _currentStep = 0;

  /// On the review page after the last form page (not when editing).
  bool _reviewing = false;

  /// The province, district and subdistrict choices loaded so far, so the
  /// review page can show names instead of ids.
  final Map<String, List<Map<String, dynamic>>> _options = {};

  // Per role, once submitting started: saved, or the message it was refused with.
  final Set<String> _savedRoles = {};
  final Map<String, String> _failedRoles = {};

  final Map<String, dynamic> _currentFormData = {};
  final Map<String, TextEditingController> _controllers = {
    'first_name': TextEditingController(),
    'last_name': TextEditingController(),
    'nickname': TextEditingController(),
    'birth_date': TextEditingController(),
    'id_card_number': TextEditingController(),
    'address_detail': TextEditingController(),
    'zip_code': TextEditingController(),
    'phone_number': TextEditingController(),
    'line': TextEditingController(),
    'salary_income': TextEditingController(text: '0.00'),
    'family_member_count': TextEditingController(text: '0'),
    'agri_worker_count': TextEditingController(text: '0'),
    'agri_experience': TextEditingController(),
  };

  bool get _editing => widget.editRole != null;

  // System log: choosing a role and filling the profile is the rest of signing
  // up, so it carries on the sign-up page's attempt. Someone who made an
  // account earlier and stopped here starts a new one. Null when adding or
  // editing a role later on.
  UserFlow? _flow;
  bool _done = false;

  /// The page reporting to the attempt. A page that closes after another took
  /// over must not say the person gave up.
  static _RegisterRolePageState? _reporting;
  final Map<String, String> _lastText = {};

  /// Report the page on screen (enter() ignores the one already reported).
  void _logStep() => _flow?.enter(_choosingRoles
      ? 'choose_role'
      : _reviewing
          ? 'review'
          : const ['personal_details', 'address', 'role_details'][_currentStep]);

  bool get _addingRole => widget.ownedRoles.isNotEmpty && !_editing;

  /// Editing: also write the shared fields (name, phone, address) into the
  /// person's other role profiles.
  bool _applyToAllRoles = false;

  /// The person's other roles that have a profile here, when editing.
  List<String> get _otherOwnedRoles => selfServiceRoles
      .where((r) => r != widget.editRole && widget.ownedRoles.contains(r))
      .toList();

  /// Picked roles in the app's usual order.
  List<String> get _rolesInOrder => selfServiceRoles.where(_pickedRoles.contains).toList();

  List<List<String>> get _steps => registrationSteps(_pickedRoles);

  int get _totalSteps => _steps.length;

  @override
  void initState() {
    super.initState();
    if (_editing) {
      _pickedRoles.add(widget.editRole!);
      _choosingRoles = false;
    }
    widget.prefill.forEach((key, value) {
      if (key.endsWith('_id')) {
        _currentFormData[key] = value;
      } else {
        _controllers[key]?.text = value;
      }
    });
    // The date pickers and the number +/- buttons change a controller without
    // an onChanged, so "ถัดไป" would stay disabled until another field is typed in.
    for (final controller in _controllers.values) {
      controller.addListener(_onAnswerChanged);
    }
    if (!_addingRole && !_editing) {
      _reporting = this;
      final open = UserFlow.current;
      _flow = open != null && open.isOpen && open.name == 'register'
          ? open
          : UserFlow.start('register', props: {'from': 'role'});
      _controllers.forEach((key, c) => _lastText[key] = c.text);
    }
    // Guided tour (docs-and-plan#313): right after sign-up only, not when
    // adding or editing a role from the profile sheet.
    if (!_addingRole && !_editing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) TourController.instance.show(TourStage.role, [TourKeys.roleFarmer, TourKeys.roleNext]);
      });
    }
  }

  void _onAnswerChanged() {
    if (_flow != null) {
      _controllers.forEach((key, c) {
        if (_lastText[key] == c.text) return;
        _lastText[key] = c.text;
        _flow?.fieldChanged(key, length: c.text.length);
      });
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (identical(_reporting, this)) {
      _reporting = null;
      if (!_done) _flow?.abandon('closed');
    }
    _controllers.forEach((_, c) {
      c.removeListener(_onAnswerChanged);
      c.dispose();
    });
    super.dispose();
  }

  bool _isRequired(String key) => isRegistrationFieldRequired(key, _pickedRoles);

  // ==========================================
  // Validation ของหน้าปัจจุบัน
  // ==========================================
  // A Thai ID card number is 13 digits (team decision: no check digit).
  static final _idCardPattern = RegExp(r'^[0-9]{13}$');

  bool _isCurrentStepValid() {
    if (_pickedRoles.isEmpty) return false;
    for (String key in _steps[_currentStep]) {
      // A badly formed ID card number blocks "next" even when the field is
      // optional: any text used to be accepted (E2E P-A1-2).
      if (key == 'id_card_number') {
        final idCard = _controllers[key]?.text.trim() ?? '';
        if (idCard.isNotEmpty && !_idCardPattern.hasMatch(idCard)) return false;
      }
      if (!_isRequired(key)) continue;

      if (key.endsWith('_id')) { // กลุ่ม Dropdown
        if (_currentFormData[key] == null) return false;
      } else { // กลุ่ม Input
        if (_controllers[key]?.text.trim().isEmpty ?? true) return false;
      }
    }
    return true;
  }

  Future<List<Map<String, dynamic>>> _getOptions(String key, {String? filterId, String? filterKey}) async {
    // No province (or district) picked yet: asking without the filter would
    // send every district (or subdistrict) in the country, about 2 MB.
    if (filterKey != null && filterId == null) return const [];
    try {
      final dynamicBloc = context.read<DynamicBloc>();
      final Map<String, String> params = {};
      if (filterKey != null && filterId != null) params[filterKey] = filterId;

      final options = await dynamicBloc.api.fetchConstants(
        key.replaceAll("_id", ""),
        queryParams: params,
      );
      _options[key] = options;
      return options;
    } catch (e) {
      return [];
    }
  }

  /// The postcode of [subdistrictId], filled in for the person. They can
  /// still change it.
  Future<void> _fillZipCode(dynamic subdistrictId) async {
    if (subdistrictId == null) return;
    try {
      final places = await context.read<DynamicBloc>().api.fetchConstants(
        'location',
        queryParams: {'subdistrict_id': '$subdistrictId'},
      );
      final zip = places.isEmpty ? null : places.first['zip_code']?.toString();
      if (zip == null || zip.isEmpty || !mounted) return;
      setState(() => _controllers['zip_code']!.text = zip);
    } catch (_) {
      // No postcode to offer: they type it.
    }
  }

  /// The name of the [key] option with [id], as its dropdown showed it.
  String _optionName(String key, dynamic id) {
    for (final option in _options[key] ?? const <Map<String, dynamic>>[]) {
      final values = option.values.toList();
      if (values.isNotEmpty && '${values.first}' == '$id') {
        return values.length > 1 ? '${values[1]}' : '$id';
      }
    }
    return '';
  }

  Map<String, dynamic> _answers() {
    final Map<String, dynamic> form = _controllers.map((k, v) => MapEntry(k, v.text.trim()));
    form.addAll(_currentFormData);
    form['salary_income'] = double.tryParse(form['salary_income'].toString()) ?? 0.0;
    form['family_member_count'] = int.tryParse(form['family_member_count'].toString()) ?? 0;
    form['agri_worker_count'] = int.tryParse(form['agri_worker_count'].toString()) ?? 0;
    return form;
  }

  /// Save every picked role not saved yet, one request each. Each answer
  /// carries a new token pair (kept by postData), so the last one holds
  /// every role.
  Future<void> _handleRegister() async {
    setState(() => _isLoading = true);
    final form = _answers();
    for (final role in _rolesInOrder) {
      if (_savedRoles.contains(role)) continue;
      final endpoint = ApiEndpoints.meRole(role);
      final service = ServiceProvider(endpoint: endpoint, isRealApi: true, storageKey: endpoint);
      try {
        // The backend takes exactly the fields of the role's profile, so the
        // form's other fields and its blank answers are left out.
        await service.postData(roleProfilePayload(role, form));
        _savedRoles.add(role);
        _failedRoles.remove(role);
      } on ServerRejection catch (e) {
        if (e.statusCode == 409) {
          // Already holds it (a double tap, or another device): that's done.
          _savedRoles.add(role);
          _failedRoles.remove(role);
        } else {
          _failedRoles[role] = e.message;
        }
      } catch (_) {
        _failedRoles[role] = 'เชื่อมต่อเซิร์ฟเวอร์ไม่ได้';
      }
    }
    if (!mounted) return;
    setState(() => _isLoading = false);

    if (_failedRoles.isNotEmpty) {
      _flow?.error('rejected');
      AppSnackBar.show(context, 'บันทึกไม่สำเร็จบางบทบาท กรุณาลองอีกครั้ง', type: AppSnackBarType.error);
      return;
    }
    _done = true;
    _flow?.finished();
    final names = _rolesInOrder.map(roleLabel).join(', ');
    AppSnackBar.show(
      context,
      _addingRole ? 'เพิ่มบทบาท$namesเรียบร้อย' : 'ลงทะเบียนสำเร็จ',
      type: AppSnackBarType.success,
    );
    // ถ้ามาจาก LiffLinkPage (login/link ผ่านแล้วแต่ยังไม่มีโปรไฟล์ตอนนั้น)
    // ให้พาไปหน้า "เชื่อมบัญชีสำเร็จ" (ปิด LIFF webview) แทนหน้า home ปกติ
    Navigator.of(context).pushNamedAndRemoveUntil(
      widget.fromLiff ? AppRoute.liffLoginSuccess : AppRoute.home,
      (route) => false,
      arguments: _addingRole ? {'openRole': _rolesInOrder.first} : null,
    );
  }

  /// Save the edited profile; with "ใช้กับบทบาทอื่นด้วย", also the shared
  /// fields of the person's other roles. A field emptied here is sent as
  /// null to clear it, unless that role requires it.
  Future<void> _handleEdit() async {
    setState(() => _isLoading = true);
    final form = _answers();
    final role = widget.editRole!;
    Map<String, dynamic> body(String target, Map<String, dynamic> answers) => {
          ...roleProfilePayload(target, answers),
          ...roleProfileClears(target, clearedFields(widget.prefill, answers, target)),
        };
    final bodies = <String, Map<String, dynamic>>{
      role: body(role, form),
      if (_applyToAllRoles)
        for (final other in _otherOwnedRoles) other: body(other, sharedAnswers(form)),
    };
    final failed = <String>[];
    String? reason;
    for (final entry in bodies.entries) {
      final endpoint = ApiEndpoints.meProfile(entry.key);
      final service = ServiceProvider(endpoint: endpoint, isRealApi: true, storageKey: endpoint);
      try {
        await service.patchData(entry.value);
      } on ServerRejection catch (e) {
        failed.add(entry.key);
        reason ??= e.message;
      } catch (_) {
        failed.add(entry.key);
        reason ??= 'เชื่อมต่อเซิร์ฟเวอร์ไม่ได้';
      }
    }
    if (!mounted) return;
    setState(() => _isLoading = false);
    if (failed.isNotEmpty) {
      AppSnackBar.show(
        context,
        'บันทึกไม่สำเร็จ (${failed.map(roleLabel).join(', ')}): $reason',
        type: AppSnackBarType.error,
      );
      return;
    }
    AppSnackBar.show(context, 'บันทึกข้อมูลเรียบร้อย', type: AppSnackBarType.success);
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    _logStep();
    return SimpleScaffold(
      title: _editing ? 'แก้ไขข้อมูล${roleLabel(widget.editRole!)}' : '',
      showBackButton: _addingRole || _editing,
      body: _choosingRoles
          ? _buildRoleSelection()
          : _reviewing
              ? _buildReview()
              : _buildPaginatedForm(),
    );
  }

  void _startForm() => setState(() {
        _choosingRoles = false;
        _currentStep = 0;
      });

  Widget _buildRoleSelection() {
    final roleCards = <Widget>[];
    for (final role in selfServiceRoles) {
      if (roleCards.isNotEmpty) roleCards.add(const SizedBox(height: 16));
      roleCards.add(role == 'farmer'
          ? TourStep(
              stepKey: TourKeys.roleFarmer,
              title: 'เลือกบทบาทของคุณ',
              description: 'บทบาทคืองานที่คุณทำ ถ้าคุณปลูกโกโก้ ลองกดที่ "เกษตรกร" '
                  '(ทำหลายอย่างก็เลือกได้มากกว่า 1 บทบาท)',
              isFirst: true,
              onTap: () => setState(() => _pickedRoles.add('farmer')),
              child: _roleCard(role),
            )
          : _roleCard(role));
    }
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: _addingRole ? 24 : 80),
                Text(
                  _addingRole ? 'เพิ่มบทบาท' : 'ลงทะเบียนเข้าใช้งาน',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                Text(
                  'คุณทำอะไรบ้าง? เลือกได้มากกว่า 1 บทบาท',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.black54),
                ),
                const SizedBox(height: 40),
                ...roleCards,
                if (!_addingRole) ...[
                  const SizedBox(height: 24),
                  Text(
                    'เพิ่มบทบาทภายหลังได้ที่หน้าโปรไฟล์',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.black45),
                  ),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(24.0),
          child: TourStep(
            stepKey: TourKeys.roleNext,
            title: 'ไปต่อ',
            description: 'เลือกบทบาทแล้ว ลองกดปุ่ม "ถัดไป" เพื่อกรอกข้อมูลของคุณ',
            isLast: true,
            onTap: _pickedRoles.isEmpty ? () {} : _startForm,
            // Full width, like the form pages' buttons.
            child: SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                onPressed: _pickedRoles.isEmpty ? null : _startForm,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  disabledBackgroundColor: Colors.grey.shade300,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: Text('ถัดไป', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.white)),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPaginatedForm() {
    final isLastStep = _currentStep == _totalSteps - 1;
    return Form(
      key: _formKey,
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24.0),
              child: Column(
                children: [
                  _buildStepIndicator(_currentStep),
                  const SizedBox(height: 32),
                  Text(
                    _stepTitle(),
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: AppColors.primary),
                  ),
                  if (_stepSubtitle() != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      _stepSubtitle()!,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.black54),
                    ),
                  ],
                  const SizedBox(height: 24),
                  _withTourStep(_buildCurrentStepFields()),
                  if (isLastStep && _editing && _otherOwnedRoles.isNotEmpty)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _applyToAllRoles,
                      onChanged: (v) => setState(() => _applyToAllRoles = v ?? false),
                      title: Text(
                        'ใช้ชื่อ เบอร์ และที่อยู่นี้กับบทบาท${_otherOwnedRoles.map(roleLabel).join(', ')}ด้วย',
                      ),
                    ),
                ],
              ),
            ),
          ),
          _buildBottomButtons(isLastStep: isLastStep, canProceed: _isCurrentStepValid()),
        ],
      ),
    );
  }

  // Guided tour (docs-and-plan#313): one step per form page and one on the
  // review. Each explains its page and closes with เข้าใจแล้ว before it is
  // filled in, as the date and address pickers open over the page.
  static const _tourPages = [
    (TourStage.roleInfo, 'ข้อมูลส่วนตัว',
        'กรอกชื่อ นามสกุล ชื่อเล่น และวันเกิด (กด + หรือ − เพื่อเปลี่ยนวัน เดือน ปี) '
            'เบอร์โทรเติมให้แล้ว กรอกครบแล้วกด "ถัดไป"'),
    (TourStage.roleAddress, 'ที่อยู่ของคุณ',
        'เลือกจังหวัด อำเภอ แล้วตำบล รหัสไปรษณีย์จะขึ้นเอง ใส่บ้านเลขที่ถ้ามี'),
    (TourStage.roleDetails, 'ข้อมูลตามบทบาท',
        'คำถามของบทบาทที่เลือก กด + หรือ − เพื่อใส่ตัวเลข '
            'จำนวนสมาชิกครอบครัวให้นับตัวคุณด้วย'),
  ];

  GlobalKey _tourKey(TourStage stage) => TourKeys.byStage[stage]!.single;

  Widget _withTourStep(Widget fields) {
    final (stage, title, description) = _tourPages[_currentStep];
    _showTourFor(stage);
    return TourStep(
      stepKey: _tourKey(stage),
      title: title,
      description: description,
      isFirst: true,
      isLast: true,
      child: fields,
    );
  }

  void _showTourFor(TourStage stage) {
    final tour = TourController.instance;
    if (!tour.wants(stage)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Roles with no questions of their own have no third page.
      if (_totalSteps < 3) tour.skipStages(const [TourStage.roleDetails]);
      tour.show(stage, [_tourKey(stage)]);
    });
  }

  /// About you, address, then the roles' own page (see registrationSteps).
  String _stepTitle() => const ['ข้อมูลส่วนตัว', 'ที่อยู่', 'ข้อมูลตามบทบาท'][_currentStep];

  String? _stepSubtitle() {
    if (_editing) return null;
    final several = _pickedRoles.length > 1;
    return switch (_currentStep) {
      0 => several ? 'ถามครั้งเดียว ใช้กับทุกบทบาทที่เลือก' : null,
      1 => several ? 'ใช้เป็นที่อยู่ติดต่อของทุกบทบาทที่เลือก' : null,
      _ => 'ข้อมูลที่บทบาทที่เลือกต้องใช้',
    };
  }

  /// After a submit that partly failed: which roles were saved, which not.
  Widget _buildSaveResults() {
    return Column(
      children: _rolesInOrder.map((role) {
        final failed = _failedRoles[role];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            failed == null ? Icons.check_circle : Icons.error,
            color: failed == null ? Colors.green : Colors.red,
          ),
          title: Text(roleLabel(role)),
          subtitle: Text(failed ?? 'บันทึกแล้ว'),
        );
      }).toList(),
    );
  }

  // ==========================================
  // Render Field ตาม Key ที่ดึงมาจาก Step
  // ==========================================
  Widget _buildCurrentStepFields() {
    final fields = _steps[_currentStep];
    if (_currentStep == 2) return _buildRoleDetailFields(fields);
    return Column(children: fields.map(_field).toList());
  }

  /// The roles' own page: one box per question group, each tagged with the
  /// roles that ask it, so a two-role person sees why it's there.
  Widget _buildRoleDetailFields(List<String> fields) {
    final idCard = fields.where((f) => f == 'id_card_number').toList();
    final farm = fields.where(farmerOwnFields.contains).toList();
    return Column(
      children: [
        if (idCard.isNotEmpty) _section('บัตรประชาชน', rolesAsking('id_card_number', _pickedRoles), idCard),
        if (farm.isNotEmpty) _section('ครัวเรือนและการทำเกษตร', const ['farmer'], farm),
      ],
    );
  }

  Widget _section(String title, List<String> roles, List<String> fields) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              for (final role in roles) _roleChip(role),
            ],
          ),
          const SizedBox(height: 12),
          ...fields.map(_field),
        ],
      ),
    );
  }

  Widget _roleChip(String role) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.primaryFaint,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        roleLabel(role),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.primary),
      ),
    );
  }

  Widget _field(String key) {
        bool isReq = _isRequired(key);

        switch(key) {
          case 'first_name': return _input(key, 'ชื่อจริง', isReq);
          case 'last_name': return _input(key, 'นามสกุล', isReq);
          case 'nickname': return _input(key, 'ชื่อเล่น', isReq);
          case 'id_card_number': return _idCardInput(key, isReq);
          case 'address_detail': return _input(key, 'ที่อยู่ (บ้านเลขที่/หมู่/ถนน)', isReq);
          case 'zip_code': return _input(key, 'รหัสไปรษณีย์', isReq);
          case 'phone_number': return _phoneInput(key, isReq);
          case 'line': return _input(key, 'Line ID', isReq);
          case 'salary_income': return FormHelper.buildNumber(label: 'รายได้เฉลี่ยต่อเดือน (บาท)', controller: _controllers[key]!, isReq: isReq);
          case 'family_member_count': return FormHelper.buildNumber(label: 'จำนวนสมาชิกครอบครัว', controller: _controllers[key]!, isReq: isReq, isInt: true);
          case 'agri_worker_count': return FormHelper.buildNumber(label: 'จำนวนแรงงานเกษตร', controller: _controllers[key]!, isReq: isReq, isInt: true);
          case 'birth_date': return FormHelper.buildDate(label: 'วัน/เดือน/ปีเกิด', controller: _controllers[key]!, isReq: isReq, allowFuture: false);
          case 'agri_experience': return FormHelper.buildDate(label: 'วันที่เริ่มทำเกษตร', controller: _controllers[key]!, isReq: isReq, allowFuture: false);

          case 'province_id':
            return _buildFilteredDropdown('province_id', 'จังหวัด', isReq: isReq,
              onChanged: (val) => setState(() {
                _currentFormData['province_id'] = val;
                _currentFormData['district_id'] = null; // รีเซ็ตอำเภอเมื่อเปลี่ยนจังหวัด
                _currentFormData['subdistrict_id'] = null;
              })
            );
          case 'district_id':
            return _buildFilteredDropdown(
              'district_id',
              DynamicApiService.isBangkokProvinceId(_currentFormData['province_id']?.toString())
                  ? 'เขต'
                  : 'อำเภอ',
              isReq: isReq,
              filterId: _currentFormData['province_id']?.toString(),
              filterKey: 'province_id',
              onChanged: (val) => setState(() {
                _currentFormData['district_id'] = val;
                _currentFormData['subdistrict_id'] = null; // รีเซ็ตตำบลเมื่อเปลี่ยนอำเภอ
              })
            );
          case 'subdistrict_id':
            return _buildFilteredDropdown(
              'subdistrict_id',
              DynamicApiService.isBangkokProvinceId(_currentFormData['province_id']?.toString())
                  ? 'แขวง'
                  : 'ตำบล',
              isReq: isReq,
              filterId: _currentFormData['district_id']?.toString(),
              filterKey: 'district_id',
              onChanged: (val) {
                setState(() => _currentFormData['subdistrict_id'] = val);
                _fillZipCode(val);
              },
            );
          default:
            return const SizedBox.shrink();
        }
  }

  Widget _input(String key, String label, bool isReq) {
    return FormHelper.buildInput(
      label: label,
      controller: _controllers[key]!,
      isReq: isReq,
      onChanged: () => setState(() {}) // อัพเดตปุ่มถัดไปเมื่อพิมพ์
    );
  }

  Widget _idCardInput(String key, bool isReq) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: FormInput(
        label: 'เลขบัตรประชาชน',
        hintText: 'ตัวเลข 13 หลัก',
        controller: _controllers[key]!,
        isRequired: isReq,
        keyboardType: TextInputType.number,
        // Digits only, at most 13, and say what is wrong while typing: the
        // disabled "ถัดไป" alone does not tell the user why.
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(13),
        ],
        autovalidateMode: AutovalidateMode.onUserInteraction,
        onChanged: (_) => setState(() {}),
        validator: (v) {
          final value = v?.trim() ?? '';
          if (value.isEmpty) return isReq ? 'กรุณาระบุเลขบัตรประชาชน' : null;
          if (!_idCardPattern.hasMatch(value)) return 'เลขบัตรประชาชนต้องเป็นตัวเลข 13 หลัก';
          return null;
        },
      ),
    );
  }

  Widget _phoneInput(String key, bool isReq) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: FormInput(
        label: 'เบอร์โทรศัพท์',
        hintText: 'เช่น 08XXXXXXXX',
        controller: _controllers[key]!,
        isRequired: isReq,
        keyboardType: TextInputType.phone,
        onChanged: (_) => setState(() {}),
        validator: (v) {
          if (!isReq) return null;
          if (v == null || v.isEmpty) return 'กรุณาระบุเบอร์โทรศัพท์';
          if (!RegExp(r'^0[0-9]{9}$').hasMatch(v)) {
            return 'เบอร์โทรต้องเป็นตัวเลข 10 หลัก (เช่น 08XXXXXXXX)';
          }
          return null;
        },
      ),
    );
  }

  Widget _buildFilteredDropdown(String key, String label, {bool isReq = false, String? filterId, String? filterKey, required Function(dynamic) onChanged}) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      key: ValueKey('${key}_$filterId'),
      future: _getOptions(key, filterId: filterId, filterKey: filterKey),
      builder: (context, snapshot) {
        return FormHelper.buildDropdown(
          label: label,
          isReq: isReq,
          isDropdown: true,
          options: snapshot.data ?? [],
          currentValue: _currentFormData[key],
          onChanged: (val) {
            _flow?.fieldChanged(key);
            onChanged(val);
            setState(() {});
          },
        );
      },
    );
  }

  /// Pages in all: the form's, plus the review page when registering.
  int get _pageCount => _totalSteps + (_editing ? 0 : 1);

  Widget _buildStepIndicator(int current) {
    final total = _pageCount;
    if (total <= 1) return const SizedBox.shrink();
    return Column(
      children: [
        Text("หน้า ${current + 1} จาก $total", style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(total, (i) => Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: current == i ? 24 : 8,
            height: 8,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: i <= current ? AppColors.primary : Colors.grey.shade300,
            ),
          )),
        ),
      ],
    );
  }

  Widget _primaryButton(String label, VoidCallback? onPressed) {
    return ElevatedButton(
      onPressed: _isLoading ? null : onPressed,
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primary,
        disabledBackgroundColor: Colors.grey.shade300,
        padding: const EdgeInsets.symmetric(vertical: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: _isLoading
          ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
          : Text(label, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.white)),
    );
  }

  Widget _secondaryButton(String label, VoidCallback? onPressed) {
    return OutlinedButton(
      onPressed: _isLoading ? null : onPressed,
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        side: BorderSide(color: Colors.grey.shade400),
      ),
      child: Text(label, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.black87)),
    );
  }

  Widget _buttons(Widget primary, Widget secondary) {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [primary, const SizedBox(height: 12), secondary],
      ),
    );
  }

  Widget _buildBottomButtons({required bool isLastStep, required bool canProceed}) {
    return _buttons(
      _primaryButton(
        isLastStep && _editing ? 'บันทึก' : 'ถัดไป',
        canProceed
            ? () {
                if (!_formKey.currentState!.validate()) return;
                if (!isLastStep) {
                  setState(() => _currentStep++);
                } else if (_editing) {
                  _handleEdit();
                } else {
                  setState(() => _reviewing = true);
                }
              }
            : null,
      ),
      _secondaryButton(
        _currentStep > 0 ? 'ย้อนกลับ' : (_editing ? 'ยกเลิก' : 'เลือกบทบาทใหม่'),
        // Once a role is saved, changing the picked roles would leave it
        // half-done; the remaining ones can only be retried.
        _currentStep == 0 && _savedRoles.isNotEmpty
            ? null
            : () {
                if (_currentStep > 0) {
                  setState(() => _currentStep--);
                } else if (_editing) {
                  Navigator.of(context).pop(false);
                } else {
                  setState(() => _choosingRoles = true); // กลับไปเลือกบทบาทใหม่
                }
              },
      ),
    );
  }

  // ==========================================
  // Review: every answer once more before saving
  // ==========================================
  String _text(String key) => _controllers[key]?.text.trim() ?? '';

  /// A date answer the Thai way ("12 มี.ค. 2515"), or as typed when it
  /// isn't a date.
  String _thaiDate(String value) {
    final date = DateTime.tryParse(value);
    if (date == null) return value;
    const months = ['ม.ค.', 'ก.พ.', 'มี.ค.', 'เม.ย.', 'พ.ค.', 'มิ.ย.', 'ก.ค.', 'ส.ค.', 'ก.ย.', 'ต.ค.', 'พ.ย.', 'ธ.ค.'];
    return '${date.day} ${months[date.month - 1]} ${date.year + 543}';
  }

  String _joined(List<String> parts, String separator) =>
      parts.where((p) => p.isNotEmpty).join(separator);

  List<String> _aboutLines() {
    final name = _joined([_text('first_name'), _text('last_name')], ' ');
    final nickname = _text('nickname');
    return [
      nickname.isEmpty ? name : '$name ($nickname)',
      if (_text('birth_date').isNotEmpty) 'เกิด ${_thaiDate(_text('birth_date'))}',
      _joined([_text('phone_number'), if (_text('line').isNotEmpty) 'LINE ${_text('line')}'], ' · '),
    ].where((line) => line.isNotEmpty).toList();
  }

  String _addressLine() {
    final bangkok = DynamicApiService.isBangkokProvinceId(_currentFormData['province_id']?.toString());
    String place(String key, String prefix) {
      final name = _optionName(key, _currentFormData[key]);
      return name.isEmpty ? '' : '$prefix$name';
    }

    return _joined([
      _text('address_detail'),
      place('subdistrict_id', bangkok ? 'แขวง' : 'ต.'),
      place('district_id', bangkok ? 'เขต' : 'อ.'),
      place('province_id', bangkok ? '' : 'จ.'),
      _text('zip_code'),
    ], ' ');
  }

  List<String> _roleDetailLines() {
    final asked = _totalSteps > 2 ? _steps[2] : const <String>[];
    return [
      if (asked.contains('id_card_number')) 'เลขบัตรประชาชน ${_text('id_card_number')}',
      if (asked.contains('salary_income'))
        _joined([
          'รายได้ ${_text('salary_income')} บาท/เดือน',
          'สมาชิก ${_text('family_member_count')} คน',
          'แรงงาน ${_text('agri_worker_count')} คน',
        ], ' · '),
      if (asked.contains('agri_experience') && _text('agri_experience').isNotEmpty)
        'เริ่มทำเกษตร ${_thaiDate(_text('agri_experience'))}',
    ];
  }

  Widget _reviewCard(String title, List<String> lines, VoidCallback? onEdit) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: textTheme.titleMedium)),
              if (onEdit != null)
                TextButton.icon(
                  onPressed: _isLoading ? null : onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 18, color: AppColors.primary),
                  label: Text('แก้ไข', style: textTheme.bodyLarge?.copyWith(color: AppColors.primary)),
                ),
            ],
          ),
          for (final line in lines)
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 12),
              child: Text(line, style: textTheme.bodyLarge?.copyWith(color: Colors.black87)),
            ),
        ],
      ),
    );
  }

  void _editStep(int step) => setState(() {
        _reviewing = false;
        _currentStep = step;
      });

  Widget _buildReview() {
    _showTourFor(TourStage.roleReview);
    final textTheme = Theme.of(context).textTheme;
    final submitLabel = _failedRoles.isNotEmpty
        ? 'ลองอีกครั้ง'
        : _addingRole
            ? 'ยืนยันเพิ่มบทบาท'
            : 'ยืนยันการสมัคร';
    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildStepIndicator(_pageCount - 1),
                const SizedBox(height: 32),
                TourStep(
                  stepKey: TourKeys.roleReview,
                  title: 'ตรวจข้อมูลก่อนสมัคร',
                  description: 'ดูว่าข้อมูลถูกไหม ผิดตรงไหนกด "แก้ไข" ที่กล่องนั้น '
                      'ถูกแล้วกดปุ่มด้านล่างเพื่อสมัคร',
                  isFirst: true,
                  isLast: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'ตรวจสอบข้อมูล',
                        textAlign: TextAlign.center,
                        style: textTheme.headlineSmall?.copyWith(color: AppColors.primary),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'ถ้ามีข้อมูลผิด แตะ "แก้ไข" เพื่อกลับไปแก้',
                        textAlign: TextAlign.center,
                        style: textTheme.bodyMedium?.copyWith(color: Colors.black54),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                _reviewCard(
                  'บทบาท',
                  [_rolesInOrder.map(roleLabel).join(', ')],
                  _savedRoles.isEmpty ? () => setState(() {
                        _reviewing = false;
                        _choosingRoles = true;
                      }) : null,
                ),
                _reviewCard('ข้อมูลส่วนตัว', _aboutLines(), () => _editStep(0)),
                _reviewCard('ที่อยู่', [_addressLine()], () => _editStep(1)),
                if (_totalSteps > 2) _reviewCard('ข้อมูลตามบทบาท', _roleDetailLines(), () => _editStep(2)),
                if (_savedRoles.isNotEmpty || _failedRoles.isNotEmpty) _buildSaveResults(),
              ],
            ),
          ),
        ),
        _buttons(
          _primaryButton(submitLabel, _handleRegister),
          _secondaryButton('ย้อนกลับ', () => _editStep(_totalSteps - 1)),
        ),
      ],
    );
  }

  static const Map<String, IconData> _roleIcons = {
    'farmer': Icons.agriculture,
    'hub_collector': Icons.local_shipping,
    'processor': Icons.factory,
  };

  Widget _roleCard(String role) {
    final owned = widget.ownedRoles.contains(role);
    final picked = _pickedRoles.contains(role);
    final title = role == 'hub_collector' ? '${roleLabel(role)} (Hub)' : roleLabel(role);
    return InkWell(
      onTap: owned
          ? null
          : () => setState(() {
                if (!_pickedRoles.remove(role)) _pickedRoles.add(role);
              }),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 20),
        decoration: BoxDecoration(
          color: owned ? Colors.grey.shade100 : Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: picked ? AppColors.primary : Colors.grey.shade200,
            width: picked ? 2 : 1,
          ),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 10, offset: const Offset(0, 5))],
        ),
        child: Row(
          children: [
            CircleAvatar(
              backgroundColor: AppColors.primary.withValues(alpha: owned ? 0.05 : 0.1),
              child: Icon(_roleIcons[role], color: owned ? Colors.grey : AppColors.primary),
            ),
            const SizedBox(width: 16),
            // Wraps on a narrow phone instead of pushing the checkbox off.
            Expanded(
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(color: owned ? Colors.grey : null),
              ),
            ),
            if (owned)
              Text('มีแล้ว', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey))
            else
              Icon(
                picked ? Icons.check_box : Icons.check_box_outline_blank,
                color: picked ? AppColors.primary : Colors.grey,
              ),
          ],
        ),
      ),
    );
  }
}
