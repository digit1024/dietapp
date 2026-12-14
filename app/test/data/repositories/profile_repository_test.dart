import 'package:dietapp/core/api/api_client.dart';
import 'package:dietapp/data/repositories/profile_repository.dart';
import 'package:dietapp/domain/models/user_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

class MockApiClient extends Mock implements ApiClient {}

void main() {
  late MockApiClient client;
  late ProfileRepository repository;

  const draft = ProfileDraft(
    goalType: 'lose',
    sex: 'female',
    age: 32,
    safetyAnswered: true,
    heightCm: 168,
    weightKg: 72,
    goalWeightKg: 65,
    goalRateKgPerWeek: 0.25,
    activityLevel: 'light',
    dietStyle: 'balanced',
  );

  Map<String, dynamic> bundleJson() => {
    'onboarding': {
      'completed_at': '2026-12-14T09:00:00',
      'version': 1,
      'required': true,
      'setup': 'done',
    },
    'profile': {
      'sex': 'female',
      'birth_year': 1994,
      'height_cm': 168,
      'weight_kg': 72,
      'activity_level': 'light',
      'goal_type': 'lose',
      'plan_mode': 'lose',
      'goal_weight_kg': 65,
      'goal_rate_kg_per_week': 0.25,
      'diet_style': 'balanced',
      'safety_flags': <String>[],
      'plan_formula_version': 1,
    },
    'plan': {
      'goals': {'calorie_goal': 1720, 'fiber_goal': 24},
      'source': 'calculated',
      'effective_rate_kg_per_week': 0.25,
      'projected_date': '2027-06-28',
      'bmr': 1449,
      'tdee': 1992,
    },
  };

  setUpAll(() {
    registerFallbackValue(<String, dynamic>{});
    registerFallbackValue(draft);
  });

  setUp(() {
    client = MockApiClient();
    repository = ProfileRepository(client);
  });

  test('fetch GETs /me/profile and maps the bundle', () async {
    when(() => client.getMap('/api/v1/me/profile'))
        .thenAnswer((_) async => bundleJson());

    final bundle = await repository.fetch();

    verify(() => client.getMap('/api/v1/me/profile')).called(1);
    expect(bundle.isCompleted, isTrue);
    expect(bundle.profile?.goalRateKgPerWeek, 0.25);
    expect(bundle.plan?.goals.calorieGoal, 1720);
  });

  test('preview POSTs the snake_case body to /me/onboarding/preview', () async {
    when(
      () => client.postMap(
        '/api/v1/me/onboarding/preview',
        body: any(named: 'body'),
      ),
    ).thenAnswer(
      (_) async => {
        'profile': bundleJson()['profile'],
        'plan': bundleJson()['plan'],
      },
    );

    final preview = await repository.preview(draft);

    final body =
        verify(
              () => client.postMap(
                '/api/v1/me/onboarding/preview',
                body: captureAny(named: 'body'),
              ),
            ).captured.single
            as Map<String, dynamic>;
    expect(body['sex'], 'female');
    expect(body['age'], 32);
    expect(body['height_cm'], 168);
    expect(body['goal_weight_kg'], 65);
    expect(body.containsKey('targets'), isFalse);
    expect(preview.onboarding.isCompleted, isFalse);
    expect(preview.plan?.projectedDate, '2027-06-28');
  });

  test('complete POSTs /me/onboarding and keeps the full bundle', () async {
    when(
      () => client.postMap('/api/v1/me/onboarding', body: any(named: 'body')),
    ).thenAnswer((_) async => bundleJson());

    final bundle = await repository.complete(draft);

    verify(
      () => client.postMap('/api/v1/me/onboarding', body: any(named: 'body')),
    ).called(1);
    expect(bundle.isCompleted, isTrue);
  });

  test('update PUTs /me/profile', () async {
    when(() => client.putMap('/api/v1/me/profile', body: any(named: 'body')))
        .thenAnswer((_) async => bundleJson());

    final bundle = await repository.update(draft);

    verify(() => client.putMap('/api/v1/me/profile', body: any(named: 'body')))
        .called(1);
    expect(bundle.isCompleted, isTrue);
  });

  test('reset POSTs the empty-body route', () async {
    when(() => client.postForEmpty('/api/v1/me/onboarding/reset'))
        .thenAnswer((_) async {});

    await repository.reset();

    verify(() => client.postForEmpty('/api/v1/me/onboarding/reset')).called(1);
  });
}
