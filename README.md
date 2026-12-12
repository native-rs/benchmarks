<picture>
  <source media="(prefers-color-scheme: dark)" srcset="media/benchmarks-dark.svg">
  <img src="media/benchmarks-light.svg" alt="Benchmarks — замеры скорости и памяти" width="100%">
</picture>

<picture><source media="(prefers-color-scheme: dark)" srcset="media/logo-dark.svg"><img src="media/logo-light.svg" width="24" height="24" alt=""></picture> Сколько ждать первого окна? Сколько памяти занимает утилита в покое? Здесь будут замеры на реальных сценариях.

Методика в разработке. Замеров приложений пока нет. · [Предложить сценарий](https://github.com/native-rs/benchmarks/issues/new)

## Что готовим

- **Измерять время, которое замечает человек.** Фиксировать время холодного запуска и первых действий, а также расход памяти.
- **Проверять изменения одинаково.** Публиковать условия замера, чтобы повторить его на той же конфигурации.
- **Замечать просадки между выпусками.** Сравнивать релизы на одинаковых сценариях.

## Пример

**От запуска до первого действия.** Замерить холодный запуск, скорость первого полезного действия и память в покое на одной конфигурации.

## В составе native.

[SDK](https://github.com/native-rs/sdk)

[Весь каталог](https://github.com/native-rs#компоненты)
