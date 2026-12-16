import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Component สำหรับ Form Input ที่นำมาใช้ซ้ำได้
class FormInput extends StatelessWidget {
  final String label;
  final String? hintText;
  final bool isPassword;
  final bool isRequired;
  final bool isTextArea; // เพิ่ม textarea mode
  final int textAreaLines; // จำนวนบรรทัด textarea
  final FormFieldValidator<String>? validator;
  final Function(String)? onChanged;
  final TextEditingController? controller;
  final TextInputType keyboardType;
  final Widget? suffixIcon;
  final Widget? prefixIcon;
  final VoidCallback? onTap;
  final bool readOnly;
  // Limits what can be typed (e.g. digits only); none by default.
  final List<TextInputFormatter>? inputFormatters;
  // When the error shows; by default only when the form is validated.
  final AutovalidateMode? autovalidateMode;

  const FormInput({
    super.key,
    required this.label,
    this.hintText,
    this.isPassword = false,
    this.isRequired = false,
    this.isTextArea = false,
    this.textAreaLines = 4,
    this.validator,
    this.controller,
    this.onChanged,
    this.keyboardType = TextInputType.text,
    this.suffixIcon,
    this.prefixIcon,
    this.onTap,
    this.readOnly = false,
    this.inputFormatters,
    this.autovalidateMode,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 16.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          /// Label
          Padding(
            padding: const EdgeInsets.only(bottom: 8.0),
            child: RichText(
              text: TextSpan(
                text: label,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: Colors.black87,
                ),
                children: [
                  if (isRequired)
                    TextSpan(
                      text: ' *',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.red),
                    ),
                ],
              ),
            ),
          ),

          /// Input Field
          TextFormField(
            controller: controller,
            onChanged: onChanged,
            obscureText: isPassword,
            keyboardType: isTextArea
                ? TextInputType.multiline
                : keyboardType,
            validator: validator,
            inputFormatters: inputFormatters,
            autovalidateMode: autovalidateMode,
            onTap: onTap,
            readOnly: readOnly,

            /// textarea support
            minLines: isTextArea ? textAreaLines : 1,
            maxLines: isTextArea ? textAreaLines : 1,

            style: Theme.of(context).textTheme.bodyLarge,
            // Borders, hint, error style and the white fill come from
            // AppTheme.inputDecorationTheme; only a read-only field differs.
            decoration: InputDecoration(
              hintText: hintText,
              fillColor: readOnly ? Colors.grey.shade100 : null,
              suffixIcon: suffixIcon,
              prefixIcon: prefixIcon,
            ),
          ),
        ],
      ),
    );
  }
}