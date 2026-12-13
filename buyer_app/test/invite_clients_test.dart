import 'package:elm_boutique/partner/invite_clients.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizePhone (= public.normalize_phone)', () {
    test('numéro sénégalais local, international, avec espaces', () {
      expect(normalizePhone('77 123 45 67'), '221771234567');
      expect(normalizePhone('+221 77 123 45 67'), '221771234567');
      expect(normalizePhone('00221771234567'), '221771234567');
      expect(normalizePhone('33 800 00 00'), '221338000000');
    });

    test('autres pays inchangés, vide → null', () {
      expect(normalizePhone('+33 6 12 34 56 78'), '33612345678');
      expect(normalizePhone(' - '), isNull);
    });
  });

  group('inviteNumber : numéro joignable par WhatsApp', () {
    test('indicatif ajouté au mobile sénégalais, même saisi avec un 0', () {
      expect(inviteNumber('77 123 45 67'), '221771234567');
      expect(inviteNumber('0 77 123 45 67'), '221771234567');
      expect(inviteNumber('+33 6 12 34 56 78'), '33612345678');
    });

    test('format national étranger ou trop court : écarté (jamais wa.me/221…)', () {
      expect(inviteNumber('06 12 34 56 78'), isNull);
      expect(inviteNumber('76 12 34 56'), isNull);
      expect(inviteNumber('1414'), isNull);
    });
  });

  group('buildInviteList', () {
    test('statuts : déjà dans l’appli, invité, à inviter ; trié par nom sans accents', () {
      final invitedAt = DateTime(2026, 12, 10);
      final list = buildInviteList(
        [
          (name: 'Moussa', phones: ['77 111 11 11']),
          (name: 'Élodie', phones: ['+221 78 222 22 22']),
          (name: 'Awa', phones: ['76 333 33 33']),
        ],
        inApp: {'221771111111'},
        invited: {'221763333333': invitedAt},
      );
      expect(list.map((c) => c.name), ['Awa', 'Élodie', 'Moussa']);
      expect(list[0].status, InviteStatus.invited);
      expect(list[0].invitedAt, invitedAt);
      expect(list[1].status, InviteStatus.toInvite);
      expect(list[2].status, InviteStatus.inApp);
    });

    test('un même numéro enregistré deux fois : un seul contact', () {
      final list = buildInviteList(
        [
          (name: 'Fatou', phones: ['77 444 44 44']),
          (name: 'Fatou Boutique', phones: ['+221774444444']),
        ],
        inApp: const {},
        invited: const {},
      );
      expect(list, hasLength(1));
    });

    test('numéro partagé avec un autre contact : son autre numéro est gardé', () {
      final list = buildInviteList(
        [
          (name: 'Fatou', phones: ['77 444 44 44']),
          (name: 'Fatou perso', phones: ['77 444 44 44', '78 999 99 99']),
        ],
        inApp: const {},
        invited: const {},
      );
      expect(list.map((c) => (c.name, c.normalized)), [
        ('Fatou', '221774444444'),
        ('Fatou perso', '221789999999'),
      ]);
    });

    test('déjà client dans l’appli sur un numéro partagé : affiché une seule fois', () {
      final list = buildInviteList(
        [
          (name: 'Fatou', phones: ['77 444 44 44']),
          (name: 'Fatou perso', phones: ['77 444 44 44', '78 999 99 99']),
        ],
        inApp: {'221774444444'},
        invited: const {},
      );
      expect(list.single.name, 'Fatou');
      expect(list.single.status, InviteStatus.inApp);
    });

    test('plusieurs numéros : celui déjà client dans l’appli est retenu', () {
      final list = buildInviteList(
        [
          (name: 'Ibrahima', phones: ['33 800 00 00', '77 555 55 55']),
        ],
        inApp: {'221775555555'},
        invited: const {},
      );
      expect(list.single.status, InviteStatus.inApp);
      expect(list.single.normalized, '221775555555');
    });

    test('numéros trop courts ignorés, contact sans nom affiché par son numéro', () {
      final list = buildInviteList(
        [
          (name: 'Service client', phones: ['1414']),
          (name: '', phones: ['77 666 66 66']),
        ],
        inApp: const {},
        invited: const {},
      );
      expect(list.single.name, '77 666 66 66');
      // Pas de « Bonjour 77… »
      expect(list.single.firstName, '');
    });
  });

  test('recherche par nom (sans accents) ou par numéro', () {
    const contact = InviteContact(
      name: 'Élodie Diop',
      phone: '78 222 22 22',
      normalized: '221782222222',
      status: InviteStatus.toInvite,
    );
    expect(inviteContactMatches(contact, 'elo'), isTrue);
    expect(inviteContactMatches(contact, 'DIOP'), isTrue);
    expect(inviteContactMatches(contact, '222 22'), isTrue);
    expect(inviteContactMatches(contact, 'awa'), isFalse);
    expect(inviteContactMatches(contact, ''), isTrue);
  });

  test('message d’invitation : prénom, boutique, ce qu’on y fait, lien', () {
    final text = clientInviteMessage(
      firstName: 'Awa',
      shopName: 'Boucherie Tokyo',
      link: 'https://www.elm-app.click/boutique/boucherie-tokyo',
      sellsProducts: true,
    );
    expect(text, startsWith('Bonjour Awa 👋'));
    expect(text, contains('Boucherie Tokyo est sur ELM Boutique : commandez en ligne'));
    expect(text, endsWith('👉 https://www.elm-app.click/boutique/boucherie-tokyo'));

    final services = clientInviteMessage(firstName: '', shopName: 'Garage', link: 'L', sellsProducts: false);
    expect(services, startsWith('Bonjour 👋\n'));
    expect(services, contains('faites vos demandes'));
  });
}
