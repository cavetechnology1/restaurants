import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cave_restaurants/features/shared/ltr_text.dart';
import 'package:cave_restaurants/core/providers/providers.dart';
import 'package:cave_restaurants/core/models/entities.dart';
import 'package:cave_restaurants/core/l10n/app_localizations.dart';
import 'package:cave_restaurants/features/shared/cave_ui.dart';

class CustomerFormScreen extends ConsumerStatefulWidget {
  const CustomerFormScreen({super.key, this.customerId});
  final int? customerId;

  @override
  ConsumerState<CustomerFormScreen> createState() => _CustomerFormScreenState();
}

class _CustomerFormScreenState extends ConsumerState<CustomerFormScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _addressCtrl = TextEditingController();
  final _cityCtrl = TextEditingController();
  final _creditCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  bool _loading = true;

  bool get _isEdit => widget.customerId != null;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  Future<void> _loadData() async {
    if (_isEdit) {
      final c = await ref
          .read(customerServiceProvider)
          .getById(widget.customerId!);
      if (c != null) {
        _nameCtrl.text = c.name;
        _phoneCtrl.text = c.phone ?? '';
        _emailCtrl.text = c.email ?? '';
        _addressCtrl.text = c.address ?? '';
        _cityCtrl.text = c.city ?? '';
        _creditCtrl.text = c.creditLimit?.toString() ?? '';
        _notesCtrl.text = c.notes ?? '';
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;

    final customer = CustomerEntity(
      id: widget.customerId ?? 0,
      name: _nameCtrl.text.trim(),
      phone: _phoneCtrl.text.trim().isEmpty ? null : _phoneCtrl.text.trim(),
      email: _emailCtrl.text.trim().isEmpty ? null : _emailCtrl.text.trim(),
      address:
          _addressCtrl.text.trim().isEmpty ? null : _addressCtrl.text.trim(),
      city: _cityCtrl.text.trim().isEmpty ? null : _cityCtrl.text.trim(),
      creditLimit: double.tryParse(_creditCtrl.text),
      notes: _notesCtrl.text.trim().isEmpty ? null : _notesCtrl.text.trim(),
    );

    final svc = ref.read(customerServiceProvider);
    int? createdId;
    if (_isEdit) {
      await svc.update(customer);
    } else {
      final result = await svc.create(customer);
      createdId = result.id;
      if (result.cloudPending && mounted) {
        CaveToast.show(context, AppLocalizations.of(context).tr('localSavedPendingCloud'));
      }
      if (result.limitReached) {
        if (mounted) {
          CaveToast.show(context, AppLocalizations.of(context).tr('customerLimitReached'));
        }
        return;
      }
    }
    // Returns the new customer's id so a caller (the POS checkout) can
    // select them straight away.
    if (mounted) Navigator.of(context).pop(createdId);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _addressCtrl.dispose();
    _cityCtrl.dispose();
    _creditCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final t = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(_isEdit ? t.tr('editCustomer') : t.tr('newCustomer')),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: Form(
              key: _formKey,
              child: Column(
                children: [
                  TextFormField(
                    controller: _nameCtrl,
                    decoration: InputDecoration(labelText: t.tr('name')),
                    validator:
                        (v) => v == null || v.isEmpty ? 'Required' : null,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _phoneCtrl,
                    textDirection: TextDirection.ltr,
                    textAlign: ltrValueAlign(context),
                    decoration: InputDecoration(labelText: t.tr('phone')),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _emailCtrl,
                    textDirection: TextDirection.ltr,
                    textAlign: ltrValueAlign(context),
                    decoration: InputDecoration(labelText: t.tr('email')),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _addressCtrl,
                    decoration: InputDecoration(labelText: t.tr('address')),
                    maxLines: 2,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _cityCtrl,
                    decoration: InputDecoration(labelText: t.tr('city')),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _creditCtrl,
                    decoration: InputDecoration(labelText: t.tr('creditLimit')),
                    keyboardType: TextInputType.number,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _notesCtrl,
                    decoration: InputDecoration(labelText: t.tr('notes')),
                    maxLines: 3,
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton(
                      onPressed: _save,
                      child: Text(t.tr('save')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
