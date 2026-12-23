import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../test_utils/widget_ref_after_await.dart';

void main() {
  List<int> linesOf(String source) => findWidgetRefAfterAwait(source).map((use) => use.line).toList();

  group('rejects', () {
    void rejects(String description, List<int> lines, String source) =>
        test(description, () => expect(linesOf(source), lines));

    rejects(
      'the finally block that broke uploads once the sheet was closed',
      [7],
      '''
Future<void> uploadAssets(BuildContext context, WidgetRef ref) async {
  ref.read(tokenProvider.notifier).state = token;
  try {
    await upload();
    if (!context.mounted) return;
  } finally {
    ref.read(tokenProvider.notifier).state = null;
  }
}
''',
    );

    rejects(
      'a read after an await in a widget state',
      [4],
      '''
class _PageState extends ConsumerState<Page> {
  Future<void> save() async {
    await store();
    ref.invalidate(provider);
  }
}
''',
    );

    rejects(
      'a read through this',
      [4],
      '''
class _PageState extends ConsumerState<Page> {
  Future<void> save() async {
    await store();
    this.ref.invalidate(provider);
  }
}
''',
    );

    rejects(
      'a ref kept in a field',
      [5],
      '''
class Observer {
  final WidgetRef ref;
  Future<void> save() async {
    await store();
    ref.invalidate(provider);
  }
}
''',
    );

    rejects(
      'a ref from a consumer builder',
      [4],
      '''
final widget = Consumer(
  builder: (context, ref, child) => Button(onPressed: () async {
    await store();
    ref.invalidate(provider);
  }),
);
''',
    );

    rejects(
      'a ref passed on after an await',
      [3],
      '''
Future<void> save(WidgetRef ref) async {
  await store();
  refresh(ref);
}
''',
    );

    rejects(
      'a read in a catch block',
      [5],
      '''
Future<void> save(WidgetRef ref) async {
  try {
    await store();
  } catch (_) {
    ref.read(provider);
  }
}
''',
    );

    rejects(
      'a read at the start of the next loop round',
      [3],
      '''
Future<void> save(WidgetRef ref) async {
  for (final item in items) {
    ref.read(provider);
    await store(item);
  }
}
''',
    );

    rejects(
      'a read inside await for',
      [3],
      '''
Future<void> save(WidgetRef ref) async {
  await for (final item in items) {
    ref.read(provider);
  }
}
''',
    );

    rejects(
      'a read when only one branch waited',
      [5],
      '''
Future<void> save(WidgetRef ref) async {
  if (slow) {
    await store();
  }
  ref.read(provider);
}
''',
    );

    rejects(
      'a read after a check that a later await made worthless',
      [5],
      '''
Future<void> save(BuildContext context, WidgetRef ref) async {
  await store();
  if (!context.mounted) return;
  await store();
  ref.read(provider);
}
''',
    );

    rejects(
      'a read on the unmounted side of a check',
      [6],
      '''
Future<void> save(BuildContext context, WidgetRef ref) async {
  await store();
  if (context.mounted) {
    ref.read(provider);
  } else {
    ref.read(provider);
  }
}
''',
    );

    rejects(
      'callbacks that run once a future is done',
      [2, 3, 4, 5],
      '''
void save(WidgetRef ref) {
  store().then((_) => ref.read(provider), onError: (_) {});
  store().whenComplete(() => ref.read(provider));
  Future.delayed(duration, () => ref.read(provider));
  Future<void>.delayed(duration, () => ref.read(provider));
}
''',
    );

    rejects(
      'a read in a mixin on a widget state',
      [4],
      '''
mixin Saves on ConsumerState<Page> {
  Future<void> save() async {
    await store();
    ref.read(provider);
  }
}
''',
    );

    rejects(
      'a closure created after an await',
      [3],
      '''
Future<void> save(WidgetRef ref) async {
  await store();
  items.forEach((item) => ref.read(provider));
}
''',
    );
  });

  group('accepts', () {
    void accepts(String description, String source) => test(description, () => expect(linesOf(source), isEmpty));

    accepts('a notifier read before the await', '''
Future<void> uploadAssets(WidgetRef ref) async {
  final token = ref.read(tokenProvider.notifier);
  try {
    await upload();
  } finally {
    token.state = null;
  }
}
''');

    accepts('a read guarded by an early return', '''
class _PageState extends ConsumerState<Page> {
  Future<void> save() async {
    await store();
    if (!mounted || failed) {
      return;
    }
    ref.read(provider);
  }
}
''');

    accepts('a read guarded by a mounted condition', '''
Future<void> save(BuildContext context, WidgetRef ref) async {
  await store();
  if (context.mounted && ref.read(provider)) {
    ref.read(provider);
  }
  final value = context.mounted ? ref.read(provider) : null;
}
''');

    accepts('a check made through the ref itself', '''
Future<void> save(WidgetRef ref) async {
  await store();
  if (!ref.context.mounted) return;
  ref.read(provider);
}
''');

    accepts('a read that runs before the await in the same statement', '''
Future<void> save(WidgetRef ref) async {
  ref.read(provider.notifier).state = await load();
}
''');

    accepts('a read in the branch that did not wait', '''
Future<void> save(WidgetRef ref) async {
  if (slow) {
    await store();
    return;
  }
  ref.read(provider);
}
''');

    accepts('a guarded read in a callback that runs later', '''
void save(BuildContext context, WidgetRef ref) {
  store().then((_) {
    if (context.mounted) {
      ref.read(provider);
    }
  });
}
''');

    accepts('a read in a timer, which dispose cancels', '''
class _PageState extends ConsumerState<Page> {
  void poll() {
    timer = Timer.periodic(duration, (_) => ref.read(provider));
  }
}
''');

    accepts('the ref of a provider, which outlives widgets', '''
final provider = FutureProvider((ref) async {
  await store();
  return ref.read(other);
});
class Counter extends Notifier<int> {
  Future<void> save() async {
    await store();
    ref.read(other);
  }
}
Future<void> save(Ref ref) async {
  await store();
  ref.read(other);
}
''');
  });

  test('no widget uses its ref after an await without checking that it is still mounted', () {
    final known = [..._knownUses];
    final added = <String>[];
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') || RegExp(r'\.(g|gr|drift|freezed)\.dart$').hasMatch(file.path)) {
        continue;
      }
      for (final use in findWidgetRefAfterAwait(file.readAsStringSync())) {
        if (!known.remove('${file.path}: ${use.source}')) {
          added.add('${file.path}:${use.line}: ${use.source}');
        }
      }
    }

    expect(
      added,
      isEmpty,
      reason:
          'A widget can be closed while its code waits, and its ref throws from then on. '
          'Read the provider or notifier into a local variable before the await, '
          'or return early with `if (!context.mounted) return;` after it. '
          'Cleanup in a finally block must use a local variable, because it has to run even when the widget is gone. '
          'Do not add the use to _knownUses.',
    );
    expect(known, isEmpty, reason: 'These uses are gone. Remove them from _knownUses.');
  });
}

const _knownUses = [
  'lib/main.dart: ref.read(appRouterProvider).pushAndPopUntil(route, predicate: (r) => r.settings.name != route!.routeName),',
  'lib/pages/library/shared_link/shared_link_edit.page.dart: ref.invalidate(sharedLinksStateProvider);',
  'lib/presentation/actions/tag.action.dart: ref.invalidate(Store.tags.forAsset);',
  'lib/presentation/actions/tag.action.dart: ref.invalidate(Store.tags.forAsset);',
  'lib/presentation/pages/album_options.page.dart: ref.invalidate(remoteAlbumSharedUsersProvider(album.id));',
  'lib/presentation/pages/album_options.page.dart: ref.invalidate(remoteAlbumSharedUsersProvider(album.id));',
  'lib/presentation/pages/edit/edit.page.dart: ref.read(editorStateProvider.notifier).setIsEditing(false);',
  'lib/presentation/pages/remote_album.page.dart: ref.invalidate(remoteAlbumSharedUsersProvider(_album.id));',
  'lib/presentation/pages/remote_album.page.dart: ref.invalidate(timelineServiceProvider);',
  'lib/services/deep_link.service.dart: AssetViewer.setAsset(ref, asset);',
  'lib/widgets/asset_viewer/cast_dialog.dart: unawaited(ref.read(castProvider.notifier).connect(type, deviceObj));',
  'lib/widgets/forms/login/login_form.dart: invalidateAllApiRepositoryProviders(ref);',
  'lib/widgets/settings/asset_list_settings/asset_list_group_settings.dart: ref.invalidate(appSettingsServiceProvider);',
  'lib/widgets/settings/asset_list_settings/asset_list_group_settings.dart: ref.invalidate(timelineServiceProvider);',
  'lib/widgets/settings/networking_settings/networking_settings.dart: await ref.read(networkProvider.notifier).openSettings();',
];
