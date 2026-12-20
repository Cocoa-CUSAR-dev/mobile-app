import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import 'package:cocoa_supply/bloc/dynamic/dynamic.dart';
import 'package:cocoa_supply/config/api_endpoints.dart';
import 'package:cocoa_supply/services/service_provider.dart';
import 'package:cocoa_supply/widgets/components/simple_scaffold.dart';
import 'package:cocoa_supply/widgets/components/form_input.dart';
import 'package:cocoa_supply/widgets/components/date_input.dart';
import 'package:cocoa_supply/widgets/components/dropdown_input.dart';
import 'package:cocoa_supply/widgets/components/gis_input.dart';
import 'package:cocoa_supply/widgets/components/upload_input.dart';
import 'package:cocoa_supply/theme/app_colors.dart';
import 'package:cocoa_supply/widgets/components/app_snackbar.dart';
import 'package:cocoa_supply/services/dynamic_api_service.dart';

class ProcessingStationRegisterPage extends StatefulWidget {
  const ProcessingStationRegisterPage({super.key});

  @override
  State<ProcessingStationRegisterPage> createState() => _ProcessingStationRegisterPageState();
}

class _ProcessingStationRegisterPageState extends State<ProcessingStationRegisterPage> {
  final _formKey = GlobalKey<FormState>();
  bool _isLoading = false;
  int _currentStep = 0;

  final Map<String, List<Map<String, dynamic>>> _dropdownOptions = {};
  late Map<String, dynamic> _currentFormData;

  final Map<String, TextEditingController> _controllers = {
    'processing_station_name': TextEditingController(),
    'found_date': TextEditingController(),
    'address_detail': TextEditingController(),
    'zip_code': TextEditingController(),
    'contact_name': TextEditingController(),
    'phone_number': TextEditingController(),
    'line': TextEditingController(),
    'facebook': TextEditingController(),
  };

  final Map<String, FileUploadController> _fileControllers = {
    'upload': FileUploadController(),
  };

  @override
  void initState() {
    super.initState();
    _currentFormData = {
      'province_id': null,
      'district_id': null,
      'subdistrict_id': null,
    };
  }

  @override
  void dispose() {
    _controllers.forEach((_, c) => c.dispose());
    super.dispose();
  }

  /// The address field each address field is narrowed by: districts of the
  /// picked province, subdistricts of the picked district.
  static const Map<String, String> _parentOf = {
    'district_id': 'province_id',
    'subdistrict_id': 'district_id',
  };

  /// The fields that hang off [key], cleared when [key] changes.
  static const Map<String, List<String>> _childrenOf = {
    'province_id': ['district_id', 'subdistrict_id'],
    'district_id': ['subdistrict_id'],
  };

  Future<List<Map<String, dynamic>>> _getOptions(String key) async {
    final parentKey = _parentOf[key];
    final parentId = parentKey == null ? null : _currentFormData[parentKey]?.toString();
    // Nothing to narrow by yet: asking without the filter would send every
    // district (or subdistrict) in the country, about 2 MB.
    if (parentKey != null && parentId == null) return const [];
    final cacheKey = parentId == null ? key : '$key?$parentId';
    final cached = _dropdownOptions[cacheKey];
    if (cached != null) return cached;
    try {
      final dynamicBloc = context.read<DynamicBloc>();
      final data = await dynamicBloc.api.fetchConstants(
        key.replaceAll("_id", ""),
        queryParams: parentKey == null ? null : {parentKey: parentId},
      );
      if (!mounted) return const [];
      // An empty list is what a failed request answers with: not kept, so
      // coming back to this step asks again (as fetchConstants does).
      if (data.isNotEmpty) _dropdownOptions[cacheKey] = data;
      return data;
    } catch (e) {
      debugPrint('Error loading options for $key: $e');
      return const [];
    }
  }

  Future<void> _handleRegister() async {
    setState(() => _isLoading = true);
    try {
      final registerService = ServiceProvider<dynamic>(
        endpoint: ApiEndpoints.processingStations,
        isRealApi: true,
        storageKey: '/processing_stations',
      );

      final Map<String, dynamic> payload = _controllers.map(
        (key, controller) => MapEntry(key, controller.text.trim()),
      );

      payload.addAll(_currentFormData);

      // ส่งข้อมูลไปยัง API
      await registerService.postData(payload);

      if (mounted) {
        AppSnackBar.show(context, 'ลงทะเบียนสถานีแปรรูปสำเร็จ', type: AppSnackBarType.success);
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        AppSnackBar.show(context, 'ข้อผิดพลาด: ${e.toString()}', type: AppSnackBarType.error);
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // รายการคำถามแยกตาม Schema
    final List<Widget> allFields = [
      _input('processing_station_name', 'ชื่อสถานีแปรรูป', isReq: true),
      _date('found_date', 'วันที่ก่อตั้ง'),
      _input('address_detail', 'ที่ตั้ง/บ้านเลขที่'),
      _dropdown('province_id', 'จังหวัด', isReq: true),
      _dropdown(
        'district_id',
        DynamicApiService.isBangkokProvinceId(_currentFormData['province_id']?.toString()) ? 'เขต' : 'อำเภอ',
        isReq: true,
      ),
      _dropdown(
        'subdistrict_id',
        DynamicApiService.isBangkokProvinceId(_currentFormData['province_id']?.toString()) ? 'แขวง' : 'ตำบล',
        isReq: true,
      ),
      _input('zip_code', 'รหัสไปรษณีย์'),
      _input('contact_name', 'ชื่อผู้ติดต่อ'),
      _phoneInput('phone_number', 'เบอร์โทรศัพท์'),
      _input('line', 'Line ID'),
      _input('facebook', 'Facebook'),
      _gis('gis', 'ตำแหน่งปัจจุบัน (GIS)'),
      _upload('upload', 'แนบภาพประกอบ'),
    ];

    int totalSteps = allFields.length;
    bool isLastStep = (_currentStep + 1) >= totalSteps;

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
                    _buildStepIndicator(totalSteps),
                    const SizedBox(height: 32),
                    Text(
                      'ข้อมูลสถานีแปรรูป',
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(color: AppColors.primary),
                    ),
                    const SizedBox(height: 24),
                    allFields[_currentStep],
                  ],
                ),
              ),
            ),
            _buildBottomButtons(isLastStep, totalSteps),
          ],
        ),
      ),
    );
  }

  // --- REUSABLE COMPONENTS (เหมือนเดิม ปรับแต่งตาม Schema ใหม่) ---

  Widget _input(String key, String label, {bool isReq = false}) {
    return FormInput(
      label: label,
      controller: _controllers[key]!,
      isRequired: isReq,
      hintText: 'กรอก$label',
      validator: (value) => (isReq && (value == null || value.isEmpty)) ? 'กรุณากรอกข้อมูล' : null,
    );
  }

  Widget _phoneInput(String key, String label) {
    return FormInput(
      label: label,
      controller: _controllers[key]!,
      isRequired: true,
      hintText: 'เช่น 08XXXXXXXX',
      keyboardType: TextInputType.phone,
      validator: (value) {
        if (value == null || value.isEmpty) return 'กรุณาระบุเบอร์โทรศัพท์';
        if (!RegExp(r'^0[0-9]{9}$').hasMatch(value)) {
          return 'เบอร์โทรต้องเป็นตัวเลข 10 หลัก (เช่น 08XXXXXXXX)';
        }
        return null;
      },
    );
  }

  Widget _date(String key, String label, {bool isReq = false}) {
    return DateInput(
      label: label,
      controller: _controllers[key]!,
      isRequired: isReq,
      allowFuture: false,
      onChanged: () => setState(() {}),
    );
  }

  Widget _dropdown(String key, String label, {bool isReq = false}) {
    final parentKey = _parentOf[key];
    final parentId = parentKey == null ? null : _currentFormData[parentKey]?.toString();
    // build() makes every step's widget, but only the current one is shown:
    // the Builder defers the fetch until this step is actually on screen.
    return Builder(
      key: ValueKey('${key}_$parentId'),
      builder: (context) => FutureBuilder<List<Map<String, dynamic>>>(
        future: _getOptions(key),
        builder: (context, snapshot) {
          final items = snapshot.data ?? const <Map<String, dynamic>>[];
          return DropdownInput<Map<String, dynamic>, dynamic>(
            label: label,
            isRequired: isReq,
            isDropdown: _parentOf.containsKey(key) || _childrenOf.containsKey(key),
            items: items,
            value: _currentFormData[key],
            onChanged: (val) {
              setState(() {
                if (_currentFormData[key] != val) {
                  for (final child in _childrenOf[key] ?? const <String>[]) {
                    _currentFormData[child] = null;
                  }
                }
                _currentFormData[key] = val;
                if (key == 'subdistrict_id') _fillZipCode(items, val);
              });
            },
            itemLabelBuilder: (opt) {
              final vals = opt.values.toList();
              return vals.length > 1 ? vals[1].toString() : '';
            },
            itemValueBuilder: (opt) {
              final vals = opt.values.toList();
              return vals.isNotEmpty ? vals.first : null;
            },
          );
        },
      ),
    );
  }

  /// The picked subdistrict's postcode into the zip code step, as the
  /// role registration does. The subdistrict list already carries it
  /// (`zip_code`), so nothing more is asked of the API. A subdistrict with no
  /// postcode leaves whatever was typed.
  void _fillZipCode(List<Map<String, dynamic>> subdistricts, dynamic subdistrictId) {
    for (final option in subdistricts) {
      if (option.values.isEmpty || option.values.first != subdistrictId) continue;
      final zip = option['zip_code']?.toString() ?? '';
      if (zip.isNotEmpty) _controllers['zip_code']!.text = zip;
      return;
    }
  }

  Widget _gis(String key, String label) {
    return GISInput(
      label: label,
      data: PolygonData(
        points: (_currentFormData[key] as List?)?.map((p) => LatLng(p['lat'], p['lng'])).toList() ?? [],
        areaM2: 0.0,
      ),
      onChanged: (newData) {
        setState(() {
          _currentFormData[key] = newData.points.isEmpty 
            ? <Map<String, double>>[] 
            : newData.points.map((p) => {'lat': p.latitude, 'lng': p.longitude}).toList();
        });
      },
      isRequired: false,
    );
  }

  Widget _upload(String key, String label) {
    return UploadInput(label: label, controller: _fileControllers[key]!);
  }

  // --- UI HELPERS ---

  Widget _buildStepIndicator(int totalSteps) {
    return Column(
      children: [
        Text("ขั้นตอนที่ ${_currentStep + 1} จาก $totalSteps", style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 8),
        LinearProgressIndicator(
          value: (_currentStep + 1) / totalSteps,
          backgroundColor: Colors.grey.shade200,
          color: AppColors.primary,
        ),
      ],
    );
  }

  Widget _buildBottomButtons(bool isLastStep, int totalSteps) {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ElevatedButton(
            onPressed: _isLoading
                ? null
                : () {
                    if (_formKey.currentState!.validate()) {
                      if (isLastStep) {
                        _handleRegister();
                      } else {
                        setState(() => _currentStep++);
                      }
                    }
                  },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            child: _isLoading
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                : Text(isLastStep ? 'ยืนยันลงทะเบียนสถานี' : 'ต่อไป', style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.white)),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => _currentStep > 0 ? setState(() => _currentStep--) : Navigator.pop(context),
            child: Text(_currentStep > 0 ? 'ย้อนกลับ' : 'ยกเลิก', style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey)),
          ),
        ],
      ),
    );
  }
}