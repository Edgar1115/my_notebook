import type { LocalDateView, MonthCalendarView } from "@desktodo/contracts";

const WEEKDAYS = ["一", "二", "三", "四", "五", "六", "日"];

export function MonthCalendar({
  calendar,
  onSelectDate,
}: {
  calendar: MonthCalendarView;
  onSelectDate: (date: LocalDateView) => void;
}) {
  return (
    <section className="month-calendar" role="group" aria-label="月历概览">
      <div className="calendar-weekdays" aria-hidden="true">
        {WEEKDAYS.map((weekday) => (
          <span className="calendar-weekday" key={weekday}>
            {weekday}
          </span>
        ))}
      </div>
      <div className="calendar-grid">
        {Array.from({ length: calendar.leadingEmptyCount }, (_, index) => (
          <span className="calendar-empty" aria-hidden="true" key={`empty-${index}`} />
        ))}
        {calendar.days.map((day) => {
          const classes = ["calendar-day"];
          if (day.hasActivity) classes.push("has-activity");
          if (day.hasEntries) classes.push("has-entries");
          else if (day.hasActivity) classes.push("activity-only");
          if (day.isToday) classes.push("is-today");
          return (
            <button
              key={day.date.date}
              type="button"
              className={classes.join(" ")}
              aria-label={day.date.longDate}
              onClick={() => onSelectDate(day.date)}
            >
              <span className="calendar-day-number">{day.day}</span>
              {day.hasEntries ? <span className="calendar-entry-dot" aria-hidden="true" /> : null}
            </button>
          );
        })}
      </div>
    </section>
  );
}
