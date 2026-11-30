<script lang="ts">
	import type { CalendarEvent, Day } from '$lib';

	let {
		timeframe = {} as Day,
		events = [] as CalendarEvent[],
		startHour = 9,
		hoursToShow = 12,
	} = $props();

	/** The UTC day (epoch ms) this page covers. */
	const dayStart = $derived(timeframe.start?.getTime() ?? NaN);

	/** Whether an event overlaps the day starting at `start` (epoch ms). */
	function coversDay(event: CalendarEvent, start: number) {
		const eventStart = event.start * 1000;
		// Day-long events carry no duration, so treat them as spanning one day.
		const span = (event.duration ?? 86400) * 1000;
		return eventStart < start + 86400000 && eventStart + span > start;
	}

	/** Day-long events on this day, shown in a strip outside the hour grid. */
	const allDayEvents = $derived.by(() => {
		if (!Number.isFinite(dayStart)) return [];
		return events
			.filter((event) => !event.duration && coversDay(event, dayStart))
			.sort((a, b) => a.name.localeCompare(b.name));
	});

	/** Timed events that fall on this day, sorted by start time. */
	const dayEvents = $derived.by(() => {
		if (!Number.isFinite(dayStart)) return [];
		return events
			.filter((event) => event.duration && coversDay(event, dayStart))
			.sort((a, b) => a.start - b.start);
	});

	/** The event's local start expressed as fractional hours within the day. */
	function startHours(event: CalendarEvent) {
		const d = new Date(event.start * 1000);
		return d.getHours() + d.getMinutes() / 60 + d.getSeconds() / 3600;
	}

	/** Position and height of an event block inside the visible hour range, in %. */
	function placement(event: CalendarEvent) {
		const start = startHours(event);
		const end = start + (event.duration ?? 0) / 3600;
		const visibleStart = Math.max(start, startHour);
		const visibleEnd = Math.min(end, startHour + hoursToShow);
		if (visibleEnd <= visibleStart) return undefined;
		return {
			top: ((visibleStart - startHour) / hoursToShow) * 100,
			height: ((visibleEnd - visibleStart) / hoursToShow) * 100,
		};
	}

	function formatTime(event: CalendarEvent) {
		return new Date(event.start * 1000).toLocaleTimeString('default', {
			hour: 'numeric',
			minute: '2-digit',
		});
	}
</script>

<div class="day-events">
	{#if allDayEvents.length}
		<div class="all-day">
			{#each allDayEvents as event (event.id || `${event.start}-${event.name}`)}
				<div class="chip" title={event.name}>
					<span class="label">All day:</span>
					{event.name}
				</div>
			{/each}
		</div>
	{/if}
	{#each dayEvents as event (event.id || `${event.start}-${event.name}`)}
		{@const spot = placement(event)}
		{#if spot}
			<div
				class="event"
				style:top="{spot.top}%"
				style:height="{spot.height}%"
				title="{event.name} ({formatTime(event)})">
				<strong>{event.name}</strong>
				<time>{formatTime(event)}</time>
			</div>
		{/if}
	{/each}
</div>

<style lang="scss">
	.day-events {
		position: absolute;
		top: 0;
		left: 0;
		right: 0;
		bottom: 0;
		pointer-events: none;
		/* Day-long events float above the grid so the hour layout stays untouched. */
		.all-day {
			position: absolute;
			top: 0;
			left: 0;
			right: 0;
			z-index: 2;
			display: flex;
			flex-direction: column;
			gap: 0.1rem;
			padding: 0 0.1rem;
			.chip {
				font-size: 1em;
				line-height: 1.2;
				text-align: left;
				padding: 0.05rem 0.35rem;
				border-left: 3px solid #1a73e8;
				color: #1a3a6b;
				overflow: hidden;
				text-overflow: ellipsis;
				white-space: nowrap;
				.label {
					font-weight: 600;
				}
			}
		}
		.event {
			position: absolute;
			left: 0;
			right: 0;
			min-height: 0.9rem;
			display: flex;
			flex-direction: column;
			align-items: flex-start;
			justify-content: center;
			overflow: hidden;
			font-size: 0.6em;
			line-height: 1.2;
			padding: 0.1rem 0.35rem;
			border-radius: 2px;
			background-color: #d4e4fb;
			border-left: 3px solid #1a73e8;
			color: #1a3a6b;
			text-align: left;
			strong {
				font-weight: 600;
				overflow: hidden;
				text-overflow: ellipsis;
				white-space: nowrap;
				text-align: left;
			}
			time {
				font-variant-numeric: tabular-nums;
				opacity: 0.85;
				text-align: left;
			}
		}
	}
</style>
