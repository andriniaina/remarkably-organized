<script lang="ts">
	import type { Day, PlannerSettings } from '$lib';
	import Grid from './Grid.svelte';
	import DayEvents from './DayEvents.svelte';

	let { settings = {} as PlannerSettings, timeframe = {} as Day } = $props();

	const startHour = $derived(
		Math.min(Math.max(Math.round(settings.dayPage?.startHour ?? 5), 0), 23),
	);
	const hoursToShow = $derived(
		Math.min(
			Math.max(Math.round(settings.dayPage?.hoursToShow ?? 17), 1),
			24 - startHour,
		),
	);
	const hourHeight = $derived(816 / hoursToShow);
</script>

<div class="day">
	<div class="hours">
		{#each new Array(hoursToShow) as _, i (i)}
			{@const hour = startHour + i}
			<div class="hour" style:height="{hourHeight}px">
				<span>
					{hour % 12 === 0 ? 12 : hour % 12}
					<small>{hour < 12 ? 'AM' : 'PM'}</small>
				</span>
			</div>
		{/each}
	</div>
	<div class="grid">
		<Grid display="dotted" />
	</div>
	<div class="events" style:top="41px">
		<DayEvents {timeframe} events={settings.events ?? []} {startHour} {hoursToShow} />
	</div>
</div>

<style lang="scss">
	.day {
		font-size: 1.1em;
		border-top: solid 1px var(--outline);
		text-align: center;
		padding: 0.5rem 0 0;
		/* Width reserved on the right for the hour labels */
		--hours-gutter: 2.5rem;
		&:nth-child(1),
		&:nth-child(2) {
			border-top: none;
		}
		&:nth-child(2n) {
			border-left: solid 1px var(--outline);
		}
		:global(.ordinal) {
			font-size: 0.75em;
			vertical-align: super;
		}
	}
	.grid {
		position: absolute;
		top: 0.5rem;
		left: 0;
		right: 0;
		bottom: 0;
	}
	.events {
		position: absolute;
		left: 0;
		/* Stop before the hour label gutter so blocks never overlap the timeline. */
		right: var(--hours-gutter);
		bottom: 0;
		z-index: 1;
	}
	.hours {
		position: absolute;
		top: 41px;
		right: 0;
		bottom: 0;
		width: var(--hours-gutter);
		z-index: 3;
		height: 100%;
		display: flex;
		flex-direction: column;
		color: var(--text-low);
		.hour {
			display: flex;
			justify-content: center;
			align-items: start;
			span {
				background-color: white;
				padding: 0.5rem;
				font-size: 0.7em;
				z-index: 1;
				display: block;
				small {
					font-size: 0.6em;
				}
			}
		}
	}
</style>
