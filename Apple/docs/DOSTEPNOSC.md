# Kontrakt dostępności Proactiview dla Apple

## Zasady

1. Każdy ekran ma jeden zwięzły tytuł nawigacyjny. Nagłówki służą wyłącznie do rzeczywistych sekcji.
2. Pola mają jawne etykiety dostępności. Placeholder nie jest nazwą pola.
3. Elementy interaktywne mają co najmniej 44×44 pkt i działają z VoiceOver, Voice Control oraz klawiaturą.
4. Wartość i stan kontrolki są oddzielone od jej nazwy, na przykład „Kamera, włączona”.
5. Zmiany połączenia są ogłaszane raz. Częściowe fragmenty transkrypcji nie przejmują fokusu i nie zalewają kolejki mowy.
6. Kompletna wiadomość transkryptu jest jednym elementem dostępności z nadawcą jako nazwą i treścią jako wartością.
7. Po zamknięciu arkusza fokus wraca do kontrolki, która go otworzyła. Po błędzie trafia do komunikatu błędu lub pierwszego pola wymagającego poprawy.
8. Kolor, dźwięk i animacja nigdy nie są jedynym nośnikiem informacji. Aplikacja respektuje Dynamic Type, większy kontrast i ograniczenie ruchu.
9. Kamera, mikrofon, latarka i udostępnianie ekranu mają niezależne, jednoznaczne stany oraz natychmiastowe potwierdzenie zmiany.
10. Destrukcyjne czynności mają nazwany cel i potwierdzenie, na przykład „Usuń rozmowę Próba”.

## Wzorce zaczerpnięte z projektów użytkownika

- ListenSDR: jawne etykiety pól, cele 44 pkt, wartości kontrolek i ręczny przebieg VoiceOver po zmianie struktury.
- NaviLive: semantyczne łączenie statusów, nazwane czynności dostępności i kontrolowane ogłoszenia.
- AccessibleGram: stabilizacja fokusu, kolejka ogłoszeń oraz unikanie konfliktu własnej mowy aplikacji z VoiceOver.

## Minimalna macierz odbioru

- iPhone: VoiceOver, Dynamic Type 200%, orientacja pionowa i pozioma, słuchawki Bluetooth, przerwanie rozmowy telefonicznej;
- iPad: Split View i klawiatura sprzętowa;
- Mac: VoiceOver, pełny dostęp z klawiatury, zmiana źródła audio, odmowa TCC dla mikrofonu, kamery i nagrywania ekranu;
- obie platformy: brak sieci, utrata WebSocketu, limit API, przerwanie odpowiedzi Gemini i wznowienie sesji.
