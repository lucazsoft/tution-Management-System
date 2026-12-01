import 'package:tms_mobile/core/navigation/android_back_coordinator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:tms_mobile/core/network/api_exception.dart';
import 'package:tms_mobile/core/providers/auth_provider.dart';

import '../data/account_repository.dart';

class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key, required this.passwordRoute});
  final String passwordRoute;

  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  final _repository = AccountRepository();
  late Future<PersonalAccount> _account;
  bool _photoBusy = false;

  String get _mobileRoute =>
      widget.passwordRoute.replaceFirst('/change-password', '/change-mobile');
  String get _emailRoute =>
      widget.passwordRoute.replaceFirst('/change-password', '/change-email');

  @override
  void initState() {
    super.initState();
    _account = _repository.load();
  }

  void _reload() => setState(() => _account = _repository.load());

  Future<void> _changePhoto() async {
    final image = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 82,
      maxWidth: 1200,
      maxHeight: 1200,
    );
    if (image == null || !mounted) return;
    setState(() => _photoBusy = true);
    try {
      final extension = image.name.toLowerCase().split('.').last;
      final mime = extension == 'png'
          ? 'image/png'
          : extension == 'webp'
              ? 'image/webp'
              : 'image/jpeg';
      await _repository.updatePhoto(await image.readAsBytes(), mime);
      if (mounted) {
        _reload();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile picture updated.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update profile picture: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _photoBusy = false);
    }
  }

  Future<void> _editName(PersonalAccount account) async {
    final saved = await showDialog<({String firstName, String lastName})>(
      context: context,
      builder: (_) => _EditNameDialog(
        account: account,
        repository: _repository,
      ),
    );
    if (saved == null || !mounted) return;
    await ref
        .read(authProvider.notifier)
        .updateDisplayName(saved.firstName, saved.lastName);
    if (!mounted) return;
    ref.invalidate(personalAccountProvider);
    _reload();
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Profile name updated.')),
    );
  }

  @override
  Widget build(BuildContext context) => PortalBackScope(child: Scaffold(
        appBar: AppBar(title: const Text('Profile settings')),
        body: FutureBuilder<PersonalAccount>(
          future: _account,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError || !snapshot.hasData) {
              return Center(
                child: FilledButton(
                    onPressed: _reload, child: const Text('Retry')),
              );
            }
            final account = snapshot.data!;
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                Center(
                  child: Stack(
                    alignment: Alignment.bottomRight,
                    children: [
                      CircleAvatar(
                        radius: 50,
                        foregroundImage: account.photoUrl?.isNotEmpty == true
                            ? NetworkImage(account.photoUrl!)
                            : null,
                        child: account.photoUrl?.isNotEmpty == true
                            ? null
                            : Text(account.initials.isEmpty
                                ? '?'
                                : account.initials),
                      ),
                      IconButton.filled(
                        tooltip: 'Change profile picture',
                        onPressed: _photoBusy ? null : _changePhoto,
                        icon: _photoBusy
                            ? const SizedBox.square(
                                dimension: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.camera_alt_rounded),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  account.name,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                Text(
                  account.institution,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 24),
                _SectionCard(
                  title: 'Personal details',
                  subtitle:
                      'Your name appears on your account and administrative records.',
                  trailing: TextButton(
                    onPressed: () => _editName(account),
                    child: const Text('Edit name'),
                  ),
                  children: [
                    _DetailRow(label: 'Name', value: account.name),
                    _DetailRow(
                      label: 'Institution',
                      value: account.institution.isEmpty
                          ? 'No institution assigned'
                          : account.institution,
                    ),
                    _DetailRow(
                      label: 'Roles & branches',
                      value: account.roles.isEmpty
                          ? 'No role assigned'
                          : account.roles
                              .map((role) => role.branchId == null
                                  ? '${role.name} · Institution-wide assignment'
                                  : '${role.name} · ${role.branchName ?? 'Assigned branch unavailable'}')
                              .join('\n'),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _SectionCard(
                  title: 'Sign-in & security',
                  subtitle:
                      'Your contact verification and sign-in protection are managed separately.',
                  children: [
                    _DetailRow(
                      label: account.loginEmailGenerated
                          ? 'Login ID'
                          : 'Login email',
                      value: account.email,
                      status: account.loginEmailGenerated
                          ? 'Issued by your institution'
                          : account.emailVerified
                              ? 'Verified'
                              : 'Verification not recorded',
                      verified: account.loginEmailGenerated ||
                          account.emailVerified,
                    ),
                    _DetailRow(
                      label: 'Security mobile',
                      value: account.usesParentPhone
                          ? "Your parent's phone"
                          : account.phone.isEmpty
                              ? 'No mobile number saved'
                              : account.phone,
                      status: account.usesParentPhone
                          ? (account.mobileVerified
                              ? 'Codes go to your parent'
                              : 'Parent must verify their phone')
                          : account.mobileVerified
                              ? 'Verified'
                              : 'Verification required',
                      verified: account.mobileVerified,
                    ),
                    _DetailRow(
                      label: 'Two-step sign-in',
                      value:
                          account.twoFactorEnabled ? 'Enabled' : 'Not enabled',
                      status: account.twoFactorEnabled
                          ? 'Protected'
                          : 'Optional protection',
                      verified: account.twoFactorEnabled,
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.alternate_email_rounded),
                        title: const Text('Change login email'),
                        subtitle: const Text('Current password required'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => context.push(_emailRoute),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.phone_android_rounded),
                        title: const Text('Change mobile number'),
                        subtitle: Text(account.usesParentPhone
                            ? "Uses your parent's number. Ask the school to change it."
                            : 'Password and SMS verification required'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        enabled: account.canManageSecurityMobile,
                        onTap: () => context.push(_mobileRoute),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Icons.lock_outline_rounded),
                        title: const Text('Change password'),
                        subtitle: const Text('Current password required'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => context.push(widget.passwordRoute),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ));
}

class _EditNameDialog extends StatefulWidget {
  const _EditNameDialog({required this.account, required this.repository});

  final PersonalAccount account;
  final AccountRepository repository;

  @override
  State<_EditNameDialog> createState() => _EditNameDialogState();
}

class _EditNameDialogState extends State<_EditNameDialog> {
  late final TextEditingController _first;
  late final TextEditingController _last;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _first = TextEditingController(text: widget.account.firstName);
    _last = TextEditingController(text: widget.account.lastName);
  }

  @override
  void dispose() {
    _first.dispose();
    _last.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final firstName = _first.text.trim();
    final lastName = _last.text.trim();
    if (firstName.isEmpty || lastName.isEmpty) {
      setState(() => _error = 'Enter your first and last name.');
      return;
    }
    if (firstName.length > 100 || lastName.length > 100) {
      setState(() => _error = 'Each name must be 100 characters or fewer.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.repository.updateName(firstName, lastName);
      if (mounted) Navigator.pop(context, saved);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = ApiException.from(error).message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Edit profile name'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _first,
              autofocus: true,
              enabled: !_saving,
              maxLength: 100,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.givenName],
              decoration: const InputDecoration(labelText: 'First name'),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _last,
              enabled: !_saving,
              maxLength: 100,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.done,
              autofillHints: const [AutofillHints.familyName],
              onSubmitted: (_) => _saving ? null : _save(),
              decoration: const InputDecoration(labelText: 'Last name'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Save'),
          ),
        ],
      );
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.subtitle,
    required this.children,
    this.trailing,
  });

  final String title;
  final String subtitle;
  final List<Widget> children;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                      child: Text(title,
                          style: Theme.of(context).textTheme.titleLarge)),
                  if (trailing != null) trailing!,
                ],
              ),
              const SizedBox(height: 4),
              Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 12),
              ...children,
            ],
          ),
        ),
      );
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.status,
    this.verified = false,
  });

  final String label;
  final String value;
  final String? status;
  final bool verified;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
                width: 112,
                child:
                    Text(label, style: Theme.of(context).textTheme.bodySmall)),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(value,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (status != null) ...[
                    const SizedBox(height: 5),
                    Text(
                      status!,
                      style: TextStyle(
                        color: verified
                            ? Colors.green.shade700
                            : Colors.orange.shade800,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
}
