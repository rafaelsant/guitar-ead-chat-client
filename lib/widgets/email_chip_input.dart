import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/app_theme.dart';

// Email entry as chips: type or paste addresses, and each one becomes a chip
// once it is followed by a comma, space, semicolon or Enter (or the field
// loses focus). Invalid addresses stay in the field with an error under it.

final RegExp _emailPattern =
    RegExp(r"^[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$");

final RegExp _separators = RegExp(r'[,;\s]+');

/// Trims and lowercases [raw]; Firestore rules compare invites in lowercase.
String normalizeEmail(String raw) => raw.trim().toLowerCase();

/// Whether [email] (already normalized) looks like an address.
bool isValidEmail(String email) => _emailPattern.hasMatch(email);

/// Splits pasted or typed text into normalized tokens, empty ones dropped.
List<String> splitEmails(String text) => text
    .split(_separators)
    .map(normalizeEmail)
    .where((e) => e.isNotEmpty)
    .toList();

/// Holds the chips and the text not yet turned into one.
class EmailChipController extends ChangeNotifier {
  EmailChipController({List<String> emails = const []}) {
    setEmails(emails);
  }

  final List<String> _emails = [];
  final TextEditingController text = TextEditingController();
  String? _error;

  /// Addresses that become an error instead of a chip, with the reason.
  Map<String, String> blocked = const {};

  List<String> get emails => List.unmodifiable(_emails);
  String? get error => _error;

  void setEmails(Iterable<String> emails) {
    _emails
      ..clear()
      ..addAll(emails.map(normalizeEmail).where(isValidEmail).toSet());
    text.clear();
    _error = null;
    notifyListeners();
  }

  void remove(String email) {
    _emails.remove(email);
    notifyListeners();
  }

  void clear() => setEmails(const []);

  /// Drops the error once the user edits the entry it was about.
  void clearError() {
    if (_error == null) return;
    _error = null;
    notifyListeners();
  }

  /// Turns the typed text into chips. Returns false, keeping the bad entries
  /// in the field and setting [error], when any of them is not an address.
  bool commitPending() {
    final rejected = <String>[];
    String? reason;
    for (final email in splitEmails(text.text)) {
      if (!isValidEmail(email)) {
        rejected.add(email);
        reason ??= '"$email" is not a valid email address.';
      } else if (blocked.containsKey(email)) {
        rejected.add(email);
        reason ??= blocked[email];
      } else if (!_emails.contains(email)) {
        _emails.add(email);
      }
    }
    text.text = rejected.join(' ');
    text.selection = TextSelection.collapsed(offset: text.text.length);
    _error = reason;
    notifyListeners();
    return rejected.isEmpty;
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }
}

class EmailChipInput extends StatefulWidget {
  final EmailChipController controller;
  final String hintText;
  final bool autofocus;

  const EmailChipInput({
    super.key,
    required this.controller,
    this.hintText = 'name@example.com',
    this.autofocus = false,
  });

  @override
  State<EmailChipInput> createState() => _EmailChipInputState();
}

class _EmailChipInputState extends State<EmailChipInput> {
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);

  EmailChipController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.addListener(_rebuild);
    _focus.addListener(() {
      if (!_focus.hasFocus && _c.text.text.trim().isNotEmpty) {
        _c.commitPending();
      }
      _rebuild();
    });
  }

  @override
  void didUpdateWidget(EmailChipInput old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_rebuild);
      widget.controller.addListener(_rebuild);
    }
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  // Backspace in an empty field removes the last chip.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.backspace &&
        _c.text.text.isEmpty &&
        _c.emails.isNotEmpty) {
      _c.remove(_c.emails.last);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onChanged(String value) {
    // A separator anywhere (typed or pasted) closes the entries before it.
    if (_separators.hasMatch(value)) {
      _c.commitPending();
    } else {
      _c.clearError();
    }
  }

  @override
  void dispose() {
    _c.removeListener(_rebuild);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const accent = AppColors.primary;
    final hasError = _c.error != null;
    final borderColor = hasError
        ? AppColors.danger
        : (_focus.hasFocus ? accent : AppColors.outline);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onTap: () => _focus.requestFocus(),
          child: Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.surfaceRaised,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: borderColor),
            ),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Padding(
                  padding: EdgeInsets.only(right: 2),
                  child: Icon(Icons.mail_outline,
                      color: AppColors.textMuted, size: 18),
                ),
                for (final email in _c.emails)
                  InputChip(
                    label: Text(email,
                        style: const TextStyle(
                            color: AppColors.textPrimary, fontSize: 13)),
                    backgroundColor: accent.withOpacity(0.2),
                    side: BorderSide(color: accent.withOpacity(0.5)),
                    deleteIconColor: AppColors.textSecondary,
                    deleteButtonTooltipMessage: 'Remove $email',
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onDeleted: () => _c.remove(email),
                  ),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 160),
                  child: IntrinsicWidth(
                    child: TextField(
                      controller: _c.text,
                      focusNode: _focus,
                      autofocus: widget.autofocus,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      style: const TextStyle(color: AppColors.textPrimary, fontSize: 14),
                      decoration: InputDecoration(
                        isDense: true,
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        contentPadding: const EdgeInsets.symmetric(vertical: 10),
                        hintText: _c.emails.isEmpty ? widget.hintText : null,
                        hintStyle: const TextStyle(color: AppColors.textMuted),
                      ),
                      onChanged: _onChanged,
                      onSubmitted: (_) {
                        _c.commitPending();
                        _focus.requestFocus();
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4, left: 4),
          child: Text(
            _c.error ?? 'Press Enter or comma after each address.',
            style: TextStyle(
                color: hasError ? AppColors.danger : AppColors.textMuted,
                fontSize: 12),
          ),
        ),
      ],
    );
  }
}
