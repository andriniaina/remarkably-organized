<script lang="ts">
	import type { PlannerSettings } from '$lib';
	import Grid from './Grid.svelte';

	let { settings = {} as PlannerSettings, todoLines = 4 } = $props();

	const startHour = $derived(Math.min(Math.max(Math.round(settings.dayPage?.startHour ?? 5), 0), 23));
	const hoursToShow = $derived(
		Math.min(Math.max(Math.round(settings.dayPage?.hoursToShow ?? 17), 1), 24 - startHour),
	);
</script>

<div class="daily-tasklist" style:--tasks-lines={todoLines}>
	<div class="tasks">
		<Grid display="todo-large" lines={todoLines} />
	</div>
	<div class="hours">
		{#each new Array(hoursToShow) as _, i (i)}
			{@const hour = startHour + i}
			<div class="hour">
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
</div>

<style lang="scss">
	.daily-tasklist {
		position: relative;
		height: calc(100% - 1rem);
		--tasks-height: calc(var(--tasks-lines, 4) * 2rem);
		font-size: 1.1em;
		border-top: solid 1px var(--outline);
		text-align: center;
		padding: 0rem 0 0;
		:global(.ordinal) {
			font-size: 0.75em;
			vertical-align: super;
		}
	}
	.tasks {
		position: relative;
		padding-top: 0rem;
		z-index: 1;
		:global(.lined) {
			grid-template-rows: repeat(var(--lines), 2rem);
			padding: 0 2rem;
		}
	}
	.grid {
		position: absolute;
		top: calc(1.5rem + var(--tasks-height));
		left: 0;
		right: 0;
		bottom: 0;
	}
	.hours {
		position: absolute;
		top: calc(0.5rem + var(--tasks-height));
		right: 0;
		bottom: 0;
		display: flex;
		flex-direction: column;
		color: var(--text-low);
		.hour {
			flex: 1 1 0;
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
