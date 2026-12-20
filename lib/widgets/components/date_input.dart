import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:cocoa_supply/theme/app_colors.dart';

class DateInput extends StatefulWidget {
  final String label;
  final bool isRequired;
  final TextEditingController controller;
  // Called after the picked date is written to [controller], so the page can
  // re-check its "next" button (it stayed disabled when the date was the last
  // field filled in).
  final VoidCallback? onChanged;
  // False for a date that has already happened (a birth date, the day someone
  // started farming): a day after today is flagged under the field and the
  // controller is emptied, so a required field keeps "ถัดไป" disabled and an
  // optional one sends nothing. Left true, any date is accepted.
  final bool allowFuture;

  const DateInput({
    super.key,
    required this.label,
    required this.controller,
    this.isRequired = false,
    this.onChanged,
    this.allowFuture = true,
  });

  @override
  State<DateInput> createState() => _DateInputState();
}

class _DateInputState extends State<DateInput> {
  late int day, month, year;
  bool _inFuture = false;

  // เพิ่ม Controller สำหรับช่องกรอก
  late TextEditingController _dayInputController;
  late TextEditingController _yearInputController;

  @override
  void initState() {
    super.initState();
    _dayInputController = TextEditingController();
    _yearInputController = TextEditingController();
    _parseInitialValue();
  }

  @override
  void dispose() {
    _dayInputController.dispose();
    _yearInputController.dispose();
    super.dispose();
  }

  void _parseInitialValue() {
    DateTime initialDate = DateTime.now();
    if (widget.controller.text.isNotEmpty) {
      try {
        initialDate = DateFormat('yyyy-MM-dd').parse(widget.controller.text);
      } catch (e) {
        initialDate = DateTime.now();
      }
    }
    day = initialDate.day;
    month = initialDate.month;
    year = initialDate.year;
    _inFuture = _isFuture(initialDate);

    // ตั้งค่าเริ่มต้นให้ช่องกรอก
    _dayInputController.text = day.toString();
    _yearInputController.text = (year + 543).toString();
  }

  bool _isFuture(DateTime date) {
    if (widget.allowFuture) return false;
    final now = DateTime.now();
    return date.isAfter(DateTime(now.year, now.month, now.day));
  }

  void _updateController() {
    // ป้องกันกรณีใส่วันที่ไม่มีจริง เช่น 31 ก.พ. DateTime จะปัดเป็น 3 มี.ค. อัตโนมัติ
    final date = DateTime(year, month, day);
    _inFuture = _isFuture(date);
    widget.controller.text = _inFuture ? '' : DateFormat('yyyy-MM-dd').format(date);
    
    // อัปเดตตัวเลขในช่องกรอกให้ตรงกับ State (กรณีเกิดจากการกดปุ่ม +/-)
    if (_dayInputController.text != date.day.toString()) {
      _dayInputController.text = date.day.toString();
    }
    if (_yearInputController.text != (date.year + 543).toString()) {
      _yearInputController.text = (date.year + 543).toString();
    }
    
    // อัปเดตตัวแปรภายในเผื่อ DateTime มีการดีดวัน (เช่น พิมพ์วันที่ 32)
    day = date.day;
    month = date.month;
    year = date.year;
    
    setState(() {});
    widget.onChanged?.call();
  }

  void _changeValue(String type, int delta) {
    if (type == 'day') {
      var date = DateTime(year, month, day + delta);
      day = date.day; month = date.month; year = date.year;
    } else if (type == 'month') {
      var newMonth = month + delta;
      if (newMonth > 12) { month = 1; year++; }
      else if (newMonth < 1) { month = 12; year--; }
      else { month = newMonth; }
    } else if (type == 'year') {
      year += delta;
    }
    _updateController();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildLabel(widget.label, widget.isRequired),
        const SizedBox(height: 12),
        Row(
          children: [
            _buildUnitPicker(
              "วัน", 
              'day', 
              isEditable: true, 
              textController: _dayInputController,
              onChanged: (val) {
                day = int.tryParse(val) ?? day;
                _updateController();
              }
            ),
            const SizedBox(width: 8),
            _buildUnitPicker("เดือน", 'month', displayValue: _getMonthName(month), flex: 2),
            const SizedBox(width: 8),
            _buildUnitPicker(
              "ปี พ.ศ.", 
              'year', 
              isEditable: true, 
              textController: _yearInputController,
              onChanged: (val) {
                int inputYear = int.tryParse(val) ?? (year + 543);
                year = inputYear - 543; // แปลง พ.ศ. เป็น ค.ศ.
                _updateController();
              }
            ),
          ],
        ),
        if (_inFuture)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'วันที่ต้องไม่เกินวันนี้',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.red),
            ),
          ),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _buildUnitPicker(
    String label, 
    String type, {
    int flex = 1, 
    String? displayValue, 
    bool isEditable = false,
    TextEditingController? textController,
    Function(String)? onChanged,
  }) {
    return Expanded(
      flex: flex,
      child: Column(
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.grey.shade600)),
          const SizedBox(height: 4),
          _stepBtn(Icons.add, () => _changeValue(type, 1), isTop: true),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 0), // ปรับ padding เพื่อครอบ TextField
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              border: Border.symmetric(vertical: BorderSide(color: Colors.grey.shade300)),
            ),
            child: isEditable 
              ? TextField(
                  controller: textController,
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onChanged: onChanged,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.bold),
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(vertical: 12),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    displayValue ?? "", 
                    textAlign: TextAlign.center, 
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.bold)
                  ),
                ),
          ),
          _stepBtn(Icons.remove, () => _changeValue(type, -1), isTop: false),
        ],
      ),
    );
  }

  Widget _stepBtn(IconData icon, VoidCallback onTap, {required bool isTop}) {
    final radius = isTop
        ? const BorderRadius.vertical(top: Radius.circular(8))
        : const BorderRadius.vertical(bottom: Radius.circular(8));
    return InkWell(
      onTap: onTap,
      borderRadius: radius,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: AppColors.inputBorder),
          borderRadius: radius,
        ),
        child: Icon(icon, size: 20, color: AppColors.primary),
      ),
    );
  }

  String _getMonthName(int m) {
    const months = ["", "ม.ค.", "ก.พ.", "มี.ค.", "เม.ย.", "พ.ค.", "มิ.ย.", "ก.ค.", "ส.ค.", "ก.ย.", "ต.ค.", "พ.ย.", "ธ.ค. "];
    return (m > 0 && m <= 12) ? months[m] : "";
  }

  Widget _buildLabel(String label, bool isRequired) {
    return RichText(
      text: TextSpan(
        text: label,
        style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.bold, color: Colors.black87),
        children: [if (isRequired) const TextSpan(text: ' *', style: TextStyle(color: Colors.red))],
      ),
    );
  }
}