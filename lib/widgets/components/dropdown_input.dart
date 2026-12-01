import 'package:flutter/material.dart';
import 'package:cocoa_supply/theme/app_colors.dart';

class DropdownInput<T, V> extends StatelessWidget {
  final String label;
  final bool isRequired;
  final List<T> items;
  final V? value;
  final ValueChanged<V?> onChanged;
  final String Function(T) itemLabelBuilder;
  final V Function(T) itemValueBuilder;
  final bool isDropdown;
  final String? Function(V?)? validator; // เพิ่ม validator สำหรับเรียกจากภายนอก

  const DropdownInput({
    super.key,
    required this.label,
    required this.items,
    required this.value,
    required this.onChanged,
    required this.itemLabelBuilder,
    required this.itemValueBuilder,
    this.isRequired = false,
    this.isDropdown = false,
    this.validator,
  });

  @override
  Widget build(BuildContext context) {
    // ใช้ FormField เพื่อจัดการสถานะ Error และ Validation
    return FormField<V>(
      initialValue: value,
      validator: validator ?? (val) {
        if (isRequired && val == null) {
          return 'กรุณาเลือกข้อมูล'; // ข้อความแจ้งเตือน
        }
        return null;
      },
      builder: (FormFieldState<V> state) {
        final bool shouldShowDropdown = isDropdown || items.length > 10;
        final bool hasError = state.hasError;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildLabel(context, label, isRequired),
            const SizedBox(height: 8),

            // ส่วนแสดงผลหลัก
            shouldShowDropdown
                ? _buildDropdownMenu(context, state, hasError)
                : _buildFullWidthChips(context, state, hasError),
            
            // แสดงข้อความ Error สีแดงใต้ Input
            if (hasError)
              Padding(
                padding: const EdgeInsets.only(top: 8, left: 4),
                child: Text(
                  state.errorText ?? '',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppColors.error,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }

  /// 🔽 ปรับปรุง DropdownMenu ให้แสดงขอบสีแดงเมื่อ Error
  Widget _buildDropdownMenu(BuildContext context, FormFieldState<V> state, bool hasError) {
    // หา Label ของค่าที่เลือกอยู่ในปัจจุบัน
    String currentLabel = "กรุณาเลือกรายการ";
    try {
      if (value != null) {
        final selectedItem = items.firstWhere((item) => itemValueBuilder(item) == value);
        currentLabel = itemLabelBuilder(selectedItem);
      }
    } catch (_) {}

    return InkWell(
      onTap: () => _showSearchDialog(state), // เมื่อกดจะเปิด Dialog ค้นหา
      borderRadius: BorderRadius.circular(4),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14), // ปรับ padding ให้ใกล้เคียงเดิม
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: hasError ? AppColors.error : AppColors.inputBorder,
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                currentLabel,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: value == null ? Colors.grey : Colors.black87
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Icon(Icons.search, color: hasError ? AppColors.error : AppColors.primary),
          ],
        ),
      ),
    );
  }

  // มือถือหลายรุ่น (เช่น Gboard ภาษาไทย) แทรกอักขระที่มองไม่เห็น เช่น zero-width
  // space ไว้เป็นตัวช่วยแบ่งคำระหว่างพิมพ์ภาษาไทย ทำให้ข้อความที่ดูเหมือนกันทุก
  // ตัวอักษรกับตัวเลือกในลิสต์ (เช่น "กรุงเทพ" vs "กรุงเทพมหานคร") ไม่ match กันเลย
  // เวลาใช้ contains() ตรงๆ — กรองอักขระที่มองไม่เห็นเหล่านี้ทิ้งก่อนเทียบ (รวมถึง
  // trim ช่องว่างหัวท้ายที่บางคีย์บอร์ดแทรกให้ตอนกดคำแนะนำ) เทียบด้วย code point
  // ตัวเลขตรงๆ ไม่ใช้ regex/ตัวอักษร invisible ฝังในซอร์สโค้ด เพื่อให้ diff อ่านได้
  static const List<int> _invisibleCodePoints = [
    0x200B, // zero width space
    0x200C, // zero width non-joiner
    0x200D, // zero width joiner
    0x200E, // left-to-right mark
    0x200F, // right-to-left mark
    0x2060, // word joiner
    0xFEFF, // zero width no-break space / BOM
    0x00AD, // soft hyphen
  ];

  static String _normalizeForSearch(String s) {
    final buffer = StringBuffer();
    for (final rune in s.runes) {
      if (!_invisibleCodePoints.contains(rune)) buffer.writeCharCode(rune);
    }
    return buffer.toString().trim().toLowerCase();
  }

  /// 🔍 ฟังก์ชันแสดง Dialog สำหรับการค้นหา
  void _showSearchDialog(FormFieldState<V> state) {
    showDialog(
      context: state.context,
      builder: (context) {
        List<T> filteredItems = List.from(items);
        
        return StatefulBuilder( // ใช้ StatefulBuilder เพื่ออัปเดตรายการค้นหาใน Dialog
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text("ค้นหา $label"),
              content: SizedBox(
                width: double.maxFinite,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      decoration: const InputDecoration(
                        hintText: 'พิมพ์เพื่อค้นหา...',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                      ),
                      onChanged: (query) {
                        setDialogState(() {
                          final normalizedQuery = _normalizeForSearch(query);
                          filteredItems = items.where((item) {
                            final text = _normalizeForSearch(itemLabelBuilder(item));
                            return text.contains(normalizedQuery);
                          }).toList();
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.of(context).size.height * 0.4,
                      ),
                      child: ListView.separated(
                        shrinkWrap: true,
                        itemCount: filteredItems.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final item = filteredItems[index];
                          final itemValue = itemValueBuilder(item);
                          final isSelected = value == itemValue;

                          return ListTile(
                            title: Text(itemLabelBuilder(item)),
                            selected: isSelected,
                            trailing: isSelected ? const Icon(Icons.check, color: AppColors.primary) : null,
                            onTap: () {
                              onChanged(itemValue);
                              state.didChange(itemValue);
                              Navigator.pop(context);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    onChanged(null);
                    state.didChange(null);
                    Navigator.pop(context);
                  },
                  child: const Text("ล้างค่า", style: TextStyle(color: Colors.red)),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text("ปิด"),
                ),
              ],
            );
          },
        );
      },
    );
  }
  
  /// 🔽 ปรับปรุง Chips ให้แสดงขอบสีแดงเมื่อ Error
  Widget _buildFullWidthChips(BuildContext context, FormFieldState<V> state, bool hasError) {
    if (items.isEmpty && !isDropdown) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8.0),
        child: Text("ไม่มีข้อมูลให้เลือก", style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: Colors.grey)),
      );
    }
    return Column(
      children: items.map((T item) {
        final itemValue = itemValueBuilder(item);
        final isSelected = value == itemValue;

        return Container(
          width: double.infinity,
          margin: const EdgeInsets.only(bottom: 8),
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 16),
              backgroundColor: isSelected ? AppColors.primary : AppColors.surface,
              side: BorderSide(
                // ถ้า Error และยังไม่ได้เลือก ให้ขอบเป็นสีแดง
                color: isSelected 
                    ? Colors.transparent 
                    : (hasError ? AppColors.error : AppColors.inputBorder),
                width: hasError ? 1.5 : 1,
              ),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
            ),
            onPressed: () {
              final val = isSelected ? null : itemValue;
              onChanged(val);
              state.didChange(val); // อัปเดตสถานะ Validation ทันทีที่กด
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  itemLabelBuilder(item),
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: isSelected ? Colors.white : Colors.black87,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
                Icon(
                  isSelected ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: isSelected ? Colors.white : (hasError ? Colors.red : Colors.grey.shade500),
                  size: 20,
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildLabel(BuildContext context, String label, bool isRequired) {
    return Text.rich(
      TextSpan(
        text: label,
        style: Theme.of(context).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.bold, color: Colors.black87),
        children: [
          if (isRequired) const TextSpan(text: ' *', style: TextStyle(color: Colors.red)),
        ],
      ),
    );
  }
}