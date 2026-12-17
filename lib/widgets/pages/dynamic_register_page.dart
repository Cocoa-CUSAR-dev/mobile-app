import 'dart:math';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

// Blocs
import 'package:cocoa_supply/bloc/dynamic/dynamic.dart';
import 'package:cocoa_supply/bloc/dynamic/autofill_offer.dart';
import 'package:cocoa_supply/bloc/dynamic/form_questions.dart';
import 'package:cocoa_supply/bloc/task/task_bloc.dart';
import 'package:cocoa_supply/bloc/task/task_state.dart';

// Components
import 'package:cocoa_supply/widgets/components/simple_scaffold.dart';
import 'package:cocoa_supply/widgets/components/tree_dot_loading.dart';
import 'package:cocoa_supply/widgets/components/form_helper.dart';
import 'package:cocoa_supply/widgets/components/autofill_offer_sheet.dart';
import 'package:cocoa_supply/widgets/components/autofill_offer_banner.dart';
import 'package:cocoa_supply/widgets/components/submit_result_view.dart';
import 'package:cocoa_supply/widgets/components/upload_input.dart';
import 'package:cocoa_supply/widgets/components/app_snackbar.dart';
import 'package:cocoa_supply/services/photo_store/photo_store.dart';
import 'package:cocoa_supply/theme/app_colors.dart';
import 'package:cocoa_supply/services/flow.dart';

class DynamicRegisterPage extends StatefulWidget {
  final String handler;
  final String taskId;
  final String status;

  const DynamicRegisterPage({
    super.key,
    required this.handler,
    required this.taskId,
    required this.status,
  });

  @override
  _DynamicRegisterPageState createState() => _DynamicRegisterPageState();
}

class _DynamicRegisterPageState extends State<DynamicRegisterPage> {
  final _formKey = GlobalKey<FormState>();
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, dynamic> _currentFormData = {};
  // คำถามแบบรูป (IMAGE): รูปที่เพิ่งเลือก ยังไม่ได้เก็บ -- กดบันทึก (หรือบันทึกร่าง)
  // แล้วเก็บลงเครื่องก่อน TaskBloc อัปโหลดให้ตอนส่ง (docs-and-plan#391, #394)
  final Map<String, FileUploadController> _photos = {};
  // ชื่อไฟล์ของรูปที่เก็บไว้ในเครื่องแล้ว (ร่าง) ต่อช่อง
  final Map<String, String> _localPhotoNames = {};
  // ช่องที่ไม่ได้ใช้ TextEditingController
  static const _noTextController = ['GEODATA', 'BOOLEAN', 'OPTION', 'IMAGE'];
  // Same limit as the backend (src/photos.py), so a photo too big is refused
  // when it is picked, not after the farmer presses save.
  static const int _maxPhotoBytes = 5 * 1024 * 1024;
  // คำถามทั้งหมดของฟอร์ม (ทุกหน้า) -- ใช้หาคำตอบลูกที่ต้องล้างเมื่อคำตอบแม่เปลี่ยน
  List<Map<String, dynamic>> _questions = const [];

  int _currentStep = 0;
  final int _fieldsPerPage = 1;
  bool _isDataInitialized = false;
  bool _isLoading = false;
  // US2-5: the "ใช้ข้อมูลเดิม?" sheet pops up by itself at most once per
  // opening; after that the offer waits in a banner until handled.
  bool _autofillOfferSeen = false;
  bool _autofillSheetOpen = false;

  // System log: this opening of the form is one attempt (tracking-plan.md).
  late final UserFlow _flow = UserFlow.start(
    'fill_form',
    props: {'mode': widget.status == 'COMPLETED' ? 'edit' : 'new', 'task_id': widget.taskId},
  );
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    _flow; // started now, so the time to load counts
    context.read<DynamicBloc>().add(LoadSchemaAndData(widget.handler, widget.taskId));
  }

  @override
  void dispose() {
    // Closed without a save: abandoned. A saved draft is also an exit.
    if (!_saved) _flow.abandon('closed');
    _controllers.forEach((_, c) => c.dispose());
    _photos.forEach((_, c) => c.dispose());
    super.dispose();
  }

  void _enterStep(List<Map<String, dynamic>> questions) {
    if (questions.isEmpty) return;
    final step = 'question:${questions.first['fieldName']}';
    if (_flow.step == step) return;
    // After this frame: entering a step is not part of building it.
    WidgetsBinding.instance.addPostFrameCallback((_) => _flow.enter(step));
  }

  // ใส่คำตอบที่มีอยู่แล้วลงฟอร์ม -- ทางเดียวที่ใช้ทั้งตอนเปิดแก้ไขงานเดิม/ร่าง
  // (TaskBloc ส่งคำตอบเก่ามา) และตอนกด "ใช้ข้อมูลเดิม" (US2-5) จึงแปลง/ใส่ค่า
  // แบบเดียวกันเสมอ ไม่มีทางที่สองที่ใส่ค่าไม่เหมือนกัน
  //
  // onlyEmpty: ใส่เฉพาะช่องที่ยังว่าง -- ใช้กับข้อเสนอ "ใช้ข้อมูลเดิม" ที่อาจกดจาก
  // แบนเนอร์หลังเกษตรกรเริ่มกรอกไปแล้ว สิ่งที่พิมพ์เองต้องไม่ถูกทับ
  void _applyPrefill(Map<String, dynamic> answer, {bool onlyEmpty = false}) {
    final toApply = onlyEmpty
        ? {for (final e in answer.entries) if (_isEmptyField(e.key)) e.key: e.value}
        : answer;
    _currentFormData.addAll(toApply);
    _loadLocalPhotoNames(toApply);
    // The form usually renders before the saved answer arrives,
    // so text controllers already exist (empty) -- fill them too.
    toApply.forEach((k, v) {
      if (v != null) _controllers[k]?.text = v.toString();
    });
    _isDataInitialized = true;
  }

  bool _isEmptyField(String key) {
    final controller = _controllers[key];
    if (controller != null && controller.text.trim().isNotEmpty) return false;
    final value = _currentFormData[key];
    return value == null || (value is String && value.isEmpty) || (value is List && value.isEmpty);
  }

  // ยังไม่ได้เริ่มกรอกอะไรเลย -- ข้อเสนอที่มาช้า (เน็ตช้า) ต้องไม่ไปทับสิ่งที่
  // เกษตรกรเริ่มพิมพ์ไปแล้ว ถ้าเริ่มแล้วก็ไม่ต้องถาม
  bool get _formIsUntouched =>
      _currentStep == 0 &&
      _currentFormData.isEmpty &&
      _controllers.values.every((c) => c.text.trim().isEmpty);

  // The offer can arrive a moment after the form opens. If the farmer hasn't
  // touched anything yet it pops up straight away; if they have, a popup
  // jumping in front of them would be in the way, so it waits in a banner
  // at the top of the form instead (AutofillOfferBanner) -- never discarded.
  void _maybeOfferAutofill(DynamicReady state) {
    final offer = state.autofillOffer;
    if (offer == null || _autofillOfferSeen) return;
    _autofillOfferSeen = true;
    if (_formIsUntouched) _openAutofillOffer(offer);
  }

  Future<void> _openAutofillOffer(AutofillOffer offer) async {
    final dynamicBloc = context.read<DynamicBloc>();
    setState(() => _autofillSheetOpen = true);
    final accepted = await AutofillOfferSheet.show(context, offer);
    if (!mounted) return;
    setState(() {
      _autofillSheetOpen = false;
      // Only fills the form -- nothing is submitted, every field stays
      // editable, and anything the farmer already typed is kept.
      if (accepted) _applyPrefill(offer.answer, onlyEmpty: true);
    });
    // Only USING the offer is final. "เริ่มใหม่" or just closing the sheet
    // leaves the form blank but keeps the offer in the banner, so a farmer
    // who changes their mind halfway through can still take it -- the
    // banner's ✕ is the way to drop it for good.
    if (accepted) dynamicBloc.add(AutofillOfferHandled());
  }

  // --- Logic เช็คความครบถ้วนของข้อมูลเพื่อเปิดปุ่ม 'ถัดไป' ---
  bool _isCurrentStepValid(List<Map<String, dynamic>> currentQuestions) {
    for (var question in currentQuestions) {
      final key = question['fieldName'] as String;
      final bool isRequired = question['isMandatory'] == true;
      if (!isRequired) continue;

      final String inputType = (question['inputType'] as String?) ?? 'VARCHAR';

      // รูป: เลือกรูปไว้แล้ว หรือมีรูปที่ส่งไปแล้ว (แก้งานเดิม)
      if (inputType == 'IMAGE') {
        final saved = _currentFormData[key];
        if (!(_photos[key]?.hasFile ?? false) && (saved == null || saved == '')) return false;
      }
      // กลุ่มที่ใช้ Controller
      else if (!_noTextController.contains(inputType)) {
        if (_controllers[key]?.text.trim().isEmpty ?? true) return false;
      }
      // กลุ่มที่เก็บใน FormData Direct
      else {
        final value = _currentFormData[key];
        if (value == null) return false;
        if (value is List && value.isEmpty) return false;
        if (value is String && value.isEmpty) return false;
      }
    }
    return true;
  }

  // --- Core Dynamic Dispatcher (เรียกใช้ FormHelper) ---
  Widget _buildDynamicControl(Map<String, dynamic> question) {
    final String key = question['fieldName'] as String;
    final String label = (question['label'] as String?) ?? key;
    final String inputType = (question['inputType'] as String?) ?? 'VARCHAR';
    final bool isReq = question['isMandatory'] == true;

    // 1. Initialize Controllers for text-based inputs
    if (!_controllers.containsKey(key) && !_noTextController.contains(inputType)) {
      final controller = TextEditingController(text: _currentFormData[key]?.toString() ?? '');
      // Every text-based box (text, number stepper, date) reports a change
      // here; the listener also fires on cursor moves, so only a new value
      // counts. The rebuild re-checks the Next/Save button: the number
      // stepper and date picker change the text without one.
      var last = controller.text;
      controller.addListener(() {
        if (controller.text == last) return;
        last = controller.text;
        _flow.fieldChanged(key, length: controller.text.length);
        if (mounted) setState(() {});
      });
      _controllers[key] = controller;
    }

    // 2. Dispatch to Helper
    switch (inputType) {
      case 'BOOLEAN':
        return FormHelper.buildCheckbox(
          label: label,
          value: _currentFormData[key] == true || _currentFormData[key] == 'true',
          onChanged: (v) => setState(() {
            _currentFormData[key] = v;
            _flow.fieldChanged(key);
          }),
        );

      case 'INT':
      case 'FLOAT':
        return FormHelper.buildNumber(
          label: label,
          controller: _controllers[key]!,
          isReq: isReq,
          isInt: inputType == 'INT',
        );

      case 'DATE':
      case 'DATETIME':
        return FormHelper.buildDate(
          label: label,
          controller: _controllers[key]!,
          isReq: isReq,
          isTime: inputType == 'DATETIME',
          onChanged: () => setState(() {}),
        );

      case 'GEODATA':
        final List<LatLng> points = (_currentFormData[key] as List?)
            ?.map((p) => LatLng(p['lat'], p['lng']))
            .toList() ?? [];
        return FormHelper.buildGIS(
          label: label,
          isReq: isReq,
          points: points,
          areaM2: (_currentFormData['${key}_area_m2'] ?? 0.0) as double,
          onChanged: (newData) => setState(() {
            _currentFormData[key] = newData.points.isEmpty
                ? <Map<String, double>>[]
                : newData.points.map((p) => {'lat': p.latitude, 'lng': p.longitude}).toList();
            _currentFormData['${key}_area_m2'] = newData.areaM2;
            _flow.fieldChanged(key, length: newData.points.length);
          }),
        );

      case 'OPTION':
        // choices มากับ question อยู่แล้ว ({id, name} ต่อรายการ) — ไม่ต้อง fetch แยก
        // US2-13: คำถามที่ขึ้นกับคำถามอื่น (แปลง -> ฟาร์ม) เหลือเฉพาะตัวเลือก
        // ของคำตอบแม่ และเปลี่ยนคำตอบแม่เมื่อไหร่ คำตอบลูกที่ไม่เข้าแล้วถูกล้าง
        final parentField = question['dependsOn'] as String?;
        return KeyedSubtree(
          // สร้างช่องใหม่เมื่อคำตอบแม่เปลี่ยน ค่าที่ช่องจำไว้จะได้ไม่ค้าง
          key: ValueKey('$key/${parentField == null ? '' : _currentFormData[parentField]}'),
          child: FormHelper.buildDropdown(
            label: label,
            isReq: isReq,
            options: visibleChoices(question, _currentFormData),
            currentValue: _currentFormData[key],
            onChanged: (val) => setState(() {
              _currentFormData[key] = val;
              _flow.fieldChanged(key);
              for (final stale in staleDependentAnswers(_questions, key, _currentFormData)) {
                _currentFormData.remove(stale);
              }
            }),
          ),
        );

      case 'IMAGE':
        final photo = _photos.putIfAbsent(key, () => FileUploadController()..addListener(() => setState(() {})));
        final saved = _currentFormData[key];
        final hasSaved = saved != null && saved != '';
        final String hint;
        if (photo.hasFile || !hasSaved) {
          hint = 'JPG, PNG หรือ WEBP ไม่เกิน 5 MB';
        } else if (localPhotoId(saved) != null) {
          // Kept on the phone (a draft, or waiting for signal).
          hint = 'เลือกรูปไว้แล้ว: ${_localPhotoNames[key] ?? '...'} ยังไม่ได้ส่ง เลือกใหม่ถ้าต้องการเปลี่ยน';
        } else {
          hint = 'ส่งรูปไว้แล้ว เลือกใหม่ถ้าต้องการเปลี่ยน';
        }
        return FormHelper.buildUpload(
          label: '$label ($hint)',
          controller: photo,
          pickFiles: _pickPhoto,
        );

      default:
        // VARCHAR และอื่นๆ ที่ไม่รู้จัก
        return FormHelper.buildInput(
          label: label,
          controller: _controllers[key]!,
          isReq: isReq,
          isTextArea: label.contains('หมายเหตุ') || label.contains('อธิบาย'),
          onChanged: () => setState(() {}),
        );
    }
  }

  Future<FilePickerResult?> _pickPhoto() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
      // Native platforms only fill `bytes` when asked; web always does.
      withData: true,
    );
    final file = result?.files.firstOrNull;
    if (file == null) return null;
    if (file.size > _maxPhotoBytes) {
      if (mounted) AppSnackBar.show(context, 'รูปต้องมีขนาดไม่เกิน 5 MB', type: AppSnackBarType.error);
      return null;
    }
    return result;
  }

  // เก็บรูปที่เลือกไว้ลงเครื่องก่อน แล้วใส่ตัวแทน "local-photo:<id>" ลงคำตอบ
  // (docs-and-plan#394) -- TaskBloc อัปโหลดรูปให้ตอนส่งจริง ทันทีถ้ามีสัญญาณ หรือ
  // ทีหลังจากคิวในเครื่องถ้าไม่มี ร่างก็เก็บตัวแทนนี้ไว้ เปิดร่างอีกครั้งรูปก็ยังอยู่
  Future<bool> _keepPickedPhotos(Map<String, dynamic> data) async {
    final picked = _photos.entries.where((e) => e.value.hasFile).toList();
    if (picked.isEmpty) return true;
    final store = context.read<TaskBloc>().photoStore;
    // Saving a photo of a few MB (IndexedDB on the web) takes a moment: keep
    // the save buttons off meanwhile, or a second tap keeps it twice and
    // sends the answer twice.
    setState(() => _isLoading = true);
    try {
      for (final entry in picked) {
        final file = entry.value.value!;
        final bytes = file.bytes;
        if (bytes == null) throw 'อ่านไฟล์รูปไม่ได้ กรุณาเลือกใหม่';
        final id = await store.save(file.name, bytes);
        // The photo this one replaces: TaskBloc prunes it once nothing
        // queued refers to it.
        data[entry.key] = localPhotoRef(id);
        _currentFormData[entry.key] = data[entry.key];
        _localPhotoNames[entry.key] = file.name;
        entry.value.clear();
      }
      return true;
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(context, 'เก็บรูปไว้ในเครื่องไม่สำเร็จ: $e', type: AppSnackBarType.error);
      }
      return false;
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ชื่อไฟล์ของรูปที่เก็บไว้ในเครื่อง (จากร่าง) เอาไว้แสดงในช่อง
  Future<void> _loadLocalPhotoNames(Map<String, dynamic> answer) async {
    final store = context.read<TaskBloc>().photoStore;
    for (final entry in answer.entries) {
      final id = localPhotoId(entry.value);
      if (id == null) continue;
      final photo = await store.read(id);
      if (!mounted) return;
      setState(() => _localPhotoNames[entry.key] = photo?.name ?? 'รูปที่เลือกไว้');
    }
  }

  // isDraft: เก็บไว้ในเครื่องอย่างเดียว ไม่ส่งขึ้น server (sync ข้ามร่างเสมอ)
  // บันทึกซ้ำจะแทนที่ร่างเดิมของงานนี้ เปิดฟอร์มครั้งหน้าจะได้ร่างนี้กลับมา
  // รูปที่เลือกไว้เก็บลงเครื่องทั้งตอนส่งและตอนบันทึกร่าง
  Future<void> _onSave({bool isDraft = false}) async {
    final data = Map<String, dynamic>.from(_currentFormData);
    _controllers.forEach((k, v) => data[k] = v.text.trim().isEmpty ? null : v.text.trim());
    if (!await _keepPickedPhotos(data)) return;
    if (!mounted) return;

    context.read<DynamicBloc>().add(SubmitForm(
      handler: widget.handler,
      taskId: widget.taskId,
      data: data,
      isEdit: widget.status == 'COMPLETED',
      isDraft: isDraft,
    ));
  }

  @override
  Widget build(BuildContext context) {
    return SimpleScaffold(
      title: '',
      body: MultiBlocListener(
        listeners: [
          BlocListener<DynamicBloc, DynamicState>(
            listener: (context, state) {
              if (state is DynamicSuccess || state is DynamicSubmitted) {
                _saved = true;
                _flow.finished();
              }
              if (state is DynamicError) _flow.error('form_error');
              if (state is DynamicSuccess) Navigator.pop(context, true);
              setState(() => _isLoading = state is DynamicLoading);
              if (state is DynamicReady) _maybeOfferAutofill(state);
            },
          ),
          BlocListener<TaskBloc, TaskState>(
            listener: (context, state) {
              if (state.currentTaskResponse != null && !_isDataInitialized) {
                setState(() => _applyPrefill(state.currentTaskResponse!));
              }
            },
          ),
        ],
        child: BlocBuilder<DynamicBloc, DynamicState>(
          builder: (context, state) {
            if (state is DynamicError) return Center(child: Text(state.message));
            // Also while a submission is being sent -- it used to render
            // nothing here once a prefilled form was submitting.
            if (state is DynamicLoading) return const Center(child: ThreeDotsLoading());
            if (state is DynamicSubmitted) {
              return SubmitResultView(
                result: state.result,
                onDone: () => Navigator.pop(context, true),
              );
            }

            if (state is DynamicReady) {
              final displayQuestions = flattenActiveQuestions(state.form);
              _questions = displayQuestions;
              _flow.formId ??= state.form['formId']?.toString() ?? state.form['id']?.toString();

              int totalSteps = (displayQuestions.length / _fieldsPerPage).ceil();
              int startIndex = _currentStep * _fieldsPerPage;
              int endIndex = min(startIndex + _fieldsPerPage, displayQuestions.length);
              final currentQuestions = displayQuestions.sublist(startIndex, endIndex);

              bool canProceed = _isCurrentStepValid(currentQuestions);
              _enterStep(currentQuestions);

              return Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          children: [
                            if (state.autofillOffer != null && !_autofillSheetOpen) ...[
                              AutofillOfferBanner(
                                offer: state.autofillOffer!,
                                onOpen: () => _openAutofillOffer(state.autofillOffer!),
                                onDismiss: () => context.read<DynamicBloc>().add(AutofillOfferHandled()),
                              ),
                              const SizedBox(height: 24),
                            ],
                            _buildStepIndicator(totalSteps),
                            const SizedBox(height: 32),
                            Text(
                              'บันทึกข้อมูล',
                              style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                                color: AppColors.primary
                              ),
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 24),
                            ...currentQuestions.map(_buildDynamicControl),
                          ],
                        ),
                      ),
                    ),
                  ),
                  _buildBottomButtons(
                    isLastStep: (_currentStep + 1) >= totalSteps,
                    canProceed: canProceed,
                  ),
                ],
              );
            }
            return const SizedBox.shrink();
          },
        ),
      ),
    );
  }

  Widget _buildStepIndicator(int totalSteps) {
    if (totalSteps <= 1) return const SizedBox.shrink();
    return Column(
      children: [
        Text("หน้า ${_currentStep + 1} จาก $totalSteps", style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(totalSteps, (i) => Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: _currentStep == i ? 24 : 8,
            height: 8,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(4),
              color: _currentStep == i ? AppColors.primary : Colors.grey.shade300,
            ),
          )),
        ),
      ],
    );
  }

  Widget _buildBottomButtons({required bool isLastStep, required bool canProceed}) {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ElevatedButton(
            onPressed: (canProceed && !_isLoading)
                ? () {
                    if (!_formKey.currentState!.validate()) {
                      _flow.invalid([for (final q in _questions.skip(_currentStep).take(_fieldsPerPage)) q['fieldName'] as String]);
                    } else {
                      if (isLastStep) {
                        _onSave();
                      } else {
                        setState(() => _currentStep++);
                      }
                    }
                  }
                : null,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              disabledBackgroundColor: Colors.grey.shade400,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: _isLoading
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                : Text(isLastStep ? 'บันทึกข้อมูล' : 'ถัดไป', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.white)),
          ),
          const SizedBox(height: 12),
          // ร่างกรอกยังไม่ครบก็เก็บได้ จึงไม่ต้องผ่าน validate
          OutlinedButton(
            onPressed: _isLoading
                ? null
                : () {
                    // A draft stays on the phone: the attempt ends here.
                    _saved = true;
                    _flow.abandon('draft');
                    _onSave(isDraft: true);
                  },
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              side: const BorderSide(color: Color(0xFF794c46)),
            ),
            child: Text('บันทึกแบบร่าง', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: const Color(0xFF794c46))),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () {
              if (_currentStep > 0) {
                _flow.back();
                setState(() => _currentStep--);
              } else {
                // Cancel on the first page: say so, rather than the
                // "closed" that leaving the page would record.
                _flow.abandon('cancel');
                Navigator.pop(context);
              }
            },
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              side: BorderSide(color: Colors.grey.shade400),
            ),
            child: Text(
              _currentStep > 0 ? 'ย้อนกลับ' : 'ยกเลิก',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.black87)
            ),
          ),
        ],
      ),
    );
  }
}
