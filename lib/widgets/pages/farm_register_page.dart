import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:cocoa_supply/bloc/dynamic/dynamic.dart';
import 'package:cocoa_supply/route.dart';
import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:cocoa_supply/services/service_provider.dart';
import 'package:cocoa_supply/services/dynamic_api_service.dart';
import 'package:cocoa_supply/services/tour_controller.dart';
import 'package:cocoa_supply/widgets/components/simple_scaffold.dart';
import 'package:cocoa_supply/widgets/components/tour_step.dart';
import 'package:cocoa_supply/widgets/components/upload_input.dart';
import 'package:cocoa_supply/widgets/components/app_snackbar.dart';
import 'package:cocoa_supply/widgets/components/form_helper.dart'; // ตรวจสอบชื่อไฟล์ให้ถูกต้อง
import 'package:cocoa_supply/theme/app_colors.dart';

class FarmRegisterPage extends StatefulWidget {
  const FarmRegisterPage({super.key});

  @override
  State<FarmRegisterPage> createState() => _FarmRegisterPageState();
}

class _FarmRegisterPageState extends State<FarmRegisterPage> {
  final _formKey = GlobalKey<FormState>();
  bool _isLoading = false;
  int _currentStep = 0;
  final int _totalSteps = 3;

  final Map<String, dynamic> _currentFormData = {};
  final Map<String, TextEditingController> _controllers = {
    'farm_name': TextEditingController(),
    'found_date': TextEditingController(),
    'contact_name': TextEditingController(),
    'phone_number': TextEditingController(),
    'zip_code': TextEditingController(),
  };

  final Map<String, FileUploadController> _fileControllers = {
    'upload': FileUploadController(),
  };

  @override
  void dispose() {
    _controllers.forEach((_, c) => c.dispose());
    super.dispose();
  }

  // --- Logic เช็คความครบถ้วนของข้อมูล (ตามที่คุณกำหนด) ---
  bool _isCurrentStepValid() {
    final currentFields = _getFieldsForStep(_currentStep);
    
    for (var field in currentFields) {
      final key = field.key;
      final prop = field.value;
      final bool isRequired = prop['is_required'] ?? false;
      final String type = prop['type'] ?? 'string';

      if (!isRequired || (type != "string" && type != "id")) continue;

      // กลุ่มที่ใช้ Controller (Text, Date)
      if (['string', 'integer', 'number', 'numeric', 'date', 'datetime', 'timestamp'].contains(type) && !key.endsWith('_id')) {
        if (_controllers[key]?.text.trim().isEmpty ?? true) return false;
      } 
      // กลุ่มที่เก็บใน FormData Direct (Dropdown, GIS, File)
      else {
        final value = _currentFormData[key];
        if (value == null) return false;
        if (value is List && value.isEmpty) return false;
        if (value is String && value.isEmpty) return false;
      }
    }
    return true;
  }

  // จำลอง Schema สำหรับแต่ละ Step เพื่อใช้ Validate
  List<MapEntry<String, dynamic>> _getFieldsForStep(int step) {
    switch (step) {
      case 0:
        return [
          const MapEntry('farm_name', {'type': 'string', 'is_required': true}),
          const MapEntry('found_date', {'type': 'date', 'is_required': true}),
          const MapEntry('contact_name', {'type': 'string', 'is_required': true}),
          const MapEntry('phone_number', {'type': 'string', 'is_required': true}),
        ];
      case 1:
        return [
          const MapEntry('province_id', {'type': 'id', 'is_required': true}),
          const MapEntry('district_id', {'type': 'id', 'is_required': true}),
          const MapEntry('subdistrict_id', {'type': 'id', 'is_required': true}),
          const MapEntry('zip_code', {'type': 'string', 'is_required': true}),
        ];
      case 2:
        return [
          const MapEntry('gis', {'type': 'gis', 'is_required': false}), // ตัวอย่าง: GIS ไม่บังคับ
          const MapEntry('upload', {'type': 'file', 'is_required': false}),
        ];
      default:
        return [];
    }
  }

  /// The postcode of [subdistrictId], filled in as the role form does. It
  /// can still be changed.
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

  // --- Dropdown Data Fetcher ---
  Future<List<Map<String, dynamic>>> _getOptions(String key, {String? filterId, String? filterKey}) async {
    if (filterKey != null && filterId == null) return [];
    try {
      final dynamicBloc = context.read<DynamicBloc>();
      final Map<String, String> params = {};
      if (filterKey != null && filterId != null) params[filterKey] = filterId;

      return await dynamicBloc.api.fetchConstants(
        key.replaceAll("_id", ""),
        queryParams: params,
      );
    } catch (e) {
      return [];
    }
  }

  // Mirrors mobile-backend's limit, so an oversized photo is refused at pick
  // time instead of after the farm has already been created.
  static const int _maxPhotoBytes = 5 * 1024 * 1024;

  Future<FilePickerResult?> _pickFarmPhoto() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
      // Native platforms only fill `bytes` when asked; web always does.
      withData: true,
    );
    final file = result?.files.firstOrNull;
    if (file == null) return null;
    if (file.size > _maxPhotoBytes) {
      if (mounted) {
        AppSnackBar.show(context, 'รูปต้องมีขนาดไม่เกิน 5 MB', type: AppSnackBarType.error);
      }
      return null;
    }
    return result;
  }

  Future<void> _handleRegister() async {
    setState(() => _isLoading = true);
    try {
      final registerService = ServiceProvider(endpoint: ApiEndpoints.farms, isRealApi: true, storageKey: 'farms');
      final Map<String, dynamic> payload = _controllers.map((k, v) => MapEntry(k, v.text.trim()));
      payload.addAll(_currentFormData);

      final response = await registerService.postData(payload);

      // The farm already exists at this point, so a failed photo upload is
      // reported but doesn't undo the registration.
      String? photoError;
      final photo = _fileControllers['upload']!.value;
      final farmId = response is Map ? response['farm_id']?.toString() : null;
      if (photo?.bytes != null && farmId != null) {
        try {
          await registerService.uploadFile(
            '$farmId/image',
            field: 'image',
            bytes: photo!.bytes!,
            filename: photo.name,
          );
        } catch (e) {
          photoError = '$e';
        }
      }

      if (mounted) {
        if (photoError == null) {
          AppSnackBar.show(context, 'ลงทะเบียนฟาร์มสำเร็จ', type: AppSnackBarType.success);
        } else {
          AppSnackBar.show(
            context,
            'ลงทะเบียนฟาร์มสำเร็จ แต่อัปโหลดรูปไม่สำเร็จ: $photoError',
            type: AppSnackBarType.info,
          );
        }
        // Land on the ฟาร์ม tab to show the new farm (and, in the guided
        // tour, add its first plot) rather than back on the home tab.
        Navigator.of(context).pushNamedAndRemoveUntil(
          AppRoute.home,
          (route) => false,
          arguments: {'openRole': 'farmer'},
        );
      }
    } catch (e) {
      if (mounted) AppSnackBar.show(context, 'Error: $e', type: AppSnackBarType.error);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // Guided tour (docs-and-plan#314): one step per form page. Each explains
  // its page and closes with เข้าใจแล้ว before anything is filled in: the
  // date, dropdown and map pickers open over the page, and a step left open
  // would sit on top of them.
  static const _tourStages = [TourStage.farmInfo, TourStage.farmAddress, TourStage.farmMap];
  static final _tourKeys = [TourKeys.farmInfo, TourKeys.farmAddress, TourKeys.farmMap];

  void _showTourForPage() {
    final stage = _tourStages[_currentStep];
    if (!TourController.instance.wants(stage)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) TourController.instance.show(stage, [_tourKeys[_currentStep]]);
    });
  }

  @override
  Widget build(BuildContext context) {
    bool canProceed = _isCurrentStepValid();
    _showTourForPage();

    return SimpleScaffold(
      title: '',
      body: Form(
        key: _formKey,
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  children: [
                    _buildStepIndicator(_totalSteps),
                    const SizedBox(height: 32),
                    Text(
                      'ลงทะเบียนข้อมูลฟาร์ม',
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: AppColors.primary),
                    ),
                    const SizedBox(height: 24),
                    _buildCurrentStepFields(),
                  ],
                ),
              ),
            ),
            _buildBottomButtons(
              isLastStep: _currentStep == _totalSteps - 1, 
              canProceed: canProceed
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCurrentStepFields() {
    switch (_currentStep) {
      case 0:
        return TourStep(
          stepKey: TourKeys.farmInfo,
          title: 'ข้อมูลฟาร์ม',
          description: 'ตั้งชื่อฟาร์ม ใส่วันที่เริ่มทำฟาร์ม และชื่อกับเบอร์ของคนที่ติดต่อได้ '
              'กรอกครบแล้วกด "ถัดไป" ด้านล่าง',
          isFirst: true,
          isLast: true,
          child: _farmInfoFields(),
        );
      case 1:
        return TourStep(
          stepKey: TourKeys.farmAddress,
          title: 'ที่อยู่ฟาร์ม',
          description: 'เลือกจังหวัดก่อน แล้วค่อยเลือกอำเภอและตำบล '
              'รหัสไปรษณีย์จะขึ้นเองเมื่อเลือกตำบล',
          isFirst: true,
          isLast: true,
          child: _farmAddressFields(),
        );
      case 2:
        // The step highlights the map field only, not the photo below it.
        return _farmMapFields();
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _farmInfoFields() {
    return Column(
      children: [
        FormHelper.buildInput(
          label: 'ชื่อฟาร์ม',
          controller: _controllers['farm_name']!,
          hintText: 'กรุณากรอกชื่อฟาร์ม',
          isReq: true,
          onChanged: () => setState(() {}),
        ),
        FormHelper.buildDate(
          label: 'วันที่ก่อตั้ง',
          controller: _controllers['found_date']!,
          isReq: true,
          allowFuture: false,
          onChanged: () => setState(() {}),
        ),
        FormHelper.buildInput(
          label: 'ชื่อผู้ติดต่อ',
          controller: _controllers['contact_name']!,
          hintText: 'กรุณากรอกชื่อผู้ติดต่อ',
          isReq: true,
          onChanged: () => setState(() {}),
        ),
        FormHelper.buildInput(
          label: 'เบอร์โทรศัพท์',
          controller: _controllers['phone_number']!,
          hintText: 'กรุณากรอกเบอร์โทรศัพท์',
          isReq: true,
          onChanged: () => setState(() {}),
        ),
      ],
    );
  }

  Widget _farmAddressFields() {
    return Column(
      children: [
        _buildFilteredDropdown('province_id', 'จังหวัด', isReq: true, 
          onChanged: (val) => setState(() {
            _currentFormData['province_id'] = val;
            _currentFormData['district_id'] = null;
            _currentFormData['subdistrict_id'] = null;
          })
        ),
        _buildFilteredDropdown(
          'district_id',
          DynamicApiService.isBangkokProvinceId(_currentFormData['province_id']?.toString())
              ? 'เขต'
              : 'อำเภอ',
          isReq: true,
          filterId: _currentFormData['province_id']?.toString(),
          filterKey: 'province_id',
          onChanged: (val) => setState(() {
            _currentFormData['district_id'] = val;
            _currentFormData['subdistrict_id'] = null;
          })
        ),
        _buildFilteredDropdown(
          'subdistrict_id',
          DynamicApiService.isBangkokProvinceId(_currentFormData['province_id']?.toString())
              ? 'แขวง'
              : 'ตำบล',
          isReq: true,
          filterId: _currentFormData['district_id']?.toString(),
          filterKey: 'district_id',
          onChanged: (val) {
            setState(() => _currentFormData['subdistrict_id'] = val);
            _fillZipCode(val);
          },
        ),
        FormHelper.buildInput(
          label: 'รหัสไปรษณีย์',
          controller: _controllers['zip_code']!,
          hintText: 'กรุณากรอกรหัสไปรษณีย์',
          isReq: true,
          onChanged: () => setState(() {}),
        ),
      ],
    );
  }

  Widget _farmMapFields() {
    return Column(
      children: [
        TourStep(
          stepKey: TourKeys.farmMap,
          title: 'ปักหมุดฟาร์ม',
          description: 'กดช่อง "ตำแหน่งฟาร์ม" เพื่อเปิดแผนที่ แตะ 1 จุดเพื่อปักหมุด '
              'หรือแตะ 3 จุดขึ้นไปรอบฟาร์มเพื่อวัดพื้นที่ แล้วกด "บันทึก" '
              'ปุ่มเป้าเล็งพาไปที่ที่คุณยืนอยู่',
          isFirst: true,
          isLast: true,
          child: FormHelper.buildGIS(
            label: 'ตำแหน่งฟาร์ม',
            points: (_currentFormData['gis'] as List?)?.map((p) => LatLng(p['lat'], p['lng'])).toList() ?? [],
            areaM2: (_currentFormData['gis_area_m2'] ?? 0.0) as double,
            onChanged: (newData) => setState(() {
              _currentFormData['gis'] = newData.points.isEmpty
                  ? <Map<String, double>>[]
                  : newData.points.map((p) => {'lat': p.latitude, 'lng': p.longitude}).toList();
              _currentFormData['gis_area_m2'] = newData.areaM2;
            }),
          ),
        ),
        const SizedBox(height: 16),
        FormHelper.buildUpload(
          label: 'รูปฟาร์ม (JPG, PNG หรือ WEBP ไม่เกิน 5 MB)',
          controller: _fileControllers['upload']!,
          pickFiles: _pickFarmPhoto,
        ),
      ],
    );
  }

  // Helper สำหรับ Dropdown ที่ต้อง Re-fetch ตาม Filter
  Widget _buildFilteredDropdown(String key, String label, {bool isReq = false, String? filterId, String? filterKey, required Function(dynamic) onChanged}) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      key: ValueKey('${key}_$filterId'),
      future: _getOptions(key, filterId: filterId, filterKey: filterKey),
      builder: (context, snapshot) {
        return FormHelper.buildDropdown(
          label: label,
          isReq: isReq,
          isDropdown: key == 'province_id' || key == 'subdistrict_id' || key == 'district_id',
          options: snapshot.data ?? [],
          currentValue: _currentFormData[key],
          onChanged: (val) {
            onChanged(val);
            setState(() {}); // Trigger Validation
          },
        );
      },
    );
  }

  Widget _buildStepIndicator(int totalSteps) {
    return Column(
      children: [
        Text("หน้า ${_currentStep + 1} จาก $totalSteps", style: Theme.of(context).textTheme.bodyLarge),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: List.generate(totalSteps, (i) => Container(
            margin: const EdgeInsets.symmetric(horizontal: 4),
            width: _currentStep == i ? 12 : 8,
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
                    if (_formKey.currentState!.validate()) {
                      if (isLastStep) {
                        _handleRegister();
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
                : Text(isLastStep ? 'ยืนยันลงทะเบียน' : 'ถัดไป', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.white)),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () {
              if (_currentStep > 0) {
                setState(() => _currentStep--);
              } else {
                Navigator.pop(context);
              }
            },
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: Text(_currentStep > 0 ? 'ย้อนกลับ' : 'ยกเลิก', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.black)),
          ),
        ],
      ),
    );
  }
}