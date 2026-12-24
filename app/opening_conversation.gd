extends RefCounted

# Fictional sample shown offline on first launch.
const MESSAGES = [
	{
		"body": "We're packing 96 field kits. Each kit needs 3 cards. The print shop sells cards in packs of 40 for $18 or 75 for $31. Which mix covers the order at the lowest cost? Check the combinations with Python and give me the cost and leftover cards in two sentences.",
		"files": [],
		"user": true
	},
	{
		"body": "To cover the 288 cards needed for the 96 field kits at the lowest cost, you should buy four 75-card packs and zero 40-card packs. This mix provides 300 cards for a total cost of $124, leaving 12 leftover cards.",
		"files": [],
		"trace": {
			"model": "gemini-4-neon",
			"reasoning_tokens": 471,
			"steps": [
				{
					"kind": "code",
					"label": "PYTHON",
					"text": "needed = 96 * 3\nbest_cost = float('inf')\nbest_combos = []\n\nmax_40 = (needed // 40) + 2\nmax_75 = (needed // 75) + 2\n\nfor n40 in range(max_40):\n    for n75 in range(max_75):\n        total_cards = n40 * 40 + n75 * 75\n        if total_cards >= needed:\n            cost = n40 * 18 + n75 * 31\n            leftover = total_cards - needed\n            if cost < best_cost:\n                best_cost = cost\n                best_combos = [(n40, n75, total_cards, cost, leftover)]\n            elif cost == best_cost:\n                best_combos.append((n40, n75, total_cards, cost, leftover))\n\nprint(f\"Needed: {needed}\")\nprint(\"Best combos (n40, n75, total_cards, cost, leftover):\")\nfor c in best_combos:\n    print(c)\n"
				},
				{
					"kind": "result",
					"label": "OUTCOME_OK",
					"text": "Needed: 288\nBest combos (n40, n75, total_cards, cost, leftover):\n(0, 4, 300, 124, 12)\n"
				},
				{
					"kind": "code",
					"label": "PYTHON",
					"text": "needed = 288\ncombos = []\nfor n75 in range(0, 6):\n    rem = max(0, needed - n75 * 75)\n    n40 = (rem + 39) // 40\n    total = n40 * 40 + n75 * 75\n    cost = n40 * 18 + n75 * 31\n    combos.append((n40, n75, total, cost, total - needed))\n\nfor c in combos:\n    print(f\"40-packs: {c[0]}, 75-packs: {c[1]}, total: {c[2]}, cost: ${c[3]}, leftover: {c[4]}\")\n"
				},
				{
					"kind": "result",
					"label": "OUTCOME_OK",
					"text": "40-packs: 8, 75-packs: 0, total: 320, cost: $144, leftover: 32\n40-packs: 6, 75-packs: 1, total: 315, cost: $139, leftover: 27\n40-packs: 4, 75-packs: 2, total: 310, cost: $134, leftover: 22\n40-packs: 2, 75-packs: 3, total: 305, cost: $129, leftover: 17\n40-packs: 0, 75-packs: 4, total: 300, cost: $124, leftover: 12\n40-packs: 0, 75-packs: 5, total: 375, cost: $155, leftover: 87\n"
				}
			]
		},
		"user": false
	},
	{
		"body": "What if we add 14 more kits? How much more should we budget?",
		"files": [],
		"user": true
	},
	{
		"body": "Adding 14 more kits brings the total to 110 kits, which requires 330 cards. The lowest-cost mix for 330 cards is four 75-card packs and one 40-card pack, giving you 340 cards (10 leftover) for a total of $142. You should budget an additional $18 compared to the original order.",
		"files": [],
		"trace": {
			"model": "gemini-4-neon",
			"reasoning_tokens": 312,
			"steps": [
				{
					"kind": "code",
					"label": "PYTHON",
					"text": "needed = (96 + 14) * 3\nbest_cost = float('inf')\nbest_combos = []\n\nfor n75 in range(0, (needed // 75) + 2):\n    rem = max(0, needed - n75 * 75)\n    n40 = (rem + 39) // 40\n    total = n40 * 40 + n75 * 75\n    cost = n40 * 18 + n75 * 31\n    leftover = total - needed\n    print(f\"40-packs: {n40}, 75-packs: {n75}, total: {total}, cost: ${cost}, leftover: {leftover}\")\n    if cost < best_cost:\n        best_cost = cost\n        best_combos = [(n40, n75, total, cost, leftover)]\n    elif cost == best_cost:\n        best_combos.append((n40, n75, total, cost, leftover))\n\nprint(f\"\\nNeeded: {needed}\")\nprint(\"Best:\", best_combos)\nprint(\"Additional budget needed:\", best_cost - 124)\n"
				},
				{
					"kind": "result",
					"label": "OUTCOME_OK",
					"text": "40-packs: 9, 75-packs: 0, total: 360, cost: $162, leftover: 30\n40-packs: 7, 75-packs: 1, total: 355, cost: $157, leftover: 25\n40-packs: 5, 75-packs: 2, total: 350, cost: $152, leftover: 20\n40-packs: 3, 75-packs: 3, total: 345, cost: $147, leftover: 15\n40-packs: 1, 75-packs: 4, total: 340, cost: $142, leftover: 10\n40-packs: 0, 75-packs: 5, total: 375, cost: $155, leftover: 45\n\nNeeded: 330\nBest: [(1, 4, 340, 142, 10)]\nAdditional budget needed: 18\n"
				}
			]
		},
		"user": false
	},
	{
		"body": "Let's stick with 110 kits. Some cards get bent in transit. If we want at least 5% extra cards on top of the 330, what should we order? Give me the pack mix, spare cards, and price.",
		"files": [],
		"user": true
	},
	{
		"body": "To include at least 5% extra cards on top of the 330 needed for 110 kits, you need a minimum of 347 cards (330 plus 16.5, rounded up).\n\nThe lowest-cost mix is five 40-card packs and two 75-card packs, which gives you 350 cards total. That leaves you with 20 spare cards over the 330 needed for the kits, for a total price of $152.",
		"files": [],
		"trace": {
			"model": "gemini-4-neon",
			"reasoning_tokens": 851,
			"steps": [
				{
					"kind": "code",
					"label": "PYTHON",
					"text": "import math\n\nbase_cards = 110 * 3\nmin_cards = math.ceil(base_cards * 1.05)\n\nbest_cost = float('inf')\nbest_combos = []\n\nfor b in range(0, math.ceil(min_cards / 75) + 1):\n    rem = max(0, min_cards - 75 * b)\n    a = math.ceil(rem / 40)\n    total_cards = 40 * a + 75 * b\n    cost = 18 * a + 31 * b\n    if cost < best_cost:\n        best_cost = cost\n        best_combos = [(a, b, total_cards, cost)]\n    elif cost == best_cost:\n        best_combos.append((a, b, total_cards, cost))\n\nprint(f\"Base: {base_cards}, Min needed (+5%): {min_cards}\")\nfor combo in best_combos:\n    a, b, tc, c = combo\n    print(f\"40-packs: {a}, 75-packs: {b}, Total Cards: {tc}, Spare (over 330): {tc - base_cards}, Cost: ${c}\")\n"
				},
				{
					"kind": "result",
					"label": "OUTCOME_OK",
					"text": "Base: 330, Min needed (+5%): 347\n40-packs: 5, 75-packs: 2, Total Cards: 350, Spare (over 330): 20, Cost: $152\n"
				}
			]
		},
		"user": false
	},
	{
		"body": "The shop just called. They only have three of the 75-card packs left. Can we still cover that buffer, and how much does the stock limit cost us?",
		"files": [],
		"user": true
	},
	{
		"body": "Yes, you can still cover the buffer with no extra cost. Since the lowest-cost order of five 40-card packs and two 75-card packs only uses two of the 75-card packs, the three-pack limit does not affect your order at all. The stock limit costs you $0, keeping your total at $152 for 350 cards.",
		"files": [],
		"trace": {
			"model": "gemini-4-neon",
			"reasoning_tokens": 211,
			"steps": [
				{
					"kind": "code",
					"label": "PYTHON",
					"text": "import math\n\nbase_cards = 330\nmin_cards = math.ceil(base_cards * 1.05)\n\nresults = []\nfor b in range(0, 4): # max 3 of 75-packs\n    rem = max(0, min_cards - 75 * b)\n    a = math.ceil(rem / 40)\n    total_cards = 40 * a + 75 * b\n    cost = 18 * a + 31 * b\n    results.append((cost, a, b, total_cards))\n\nresults.sort()\nfor r in results:\n    print(f\"Cost: ${r[0]}, 40-packs: {r[1]}, 75-packs: {r[2]}, Total Cards: {r[3]}\")\n"
				},
				{
					"kind": "result",
					"label": "OUTCOME_OK",
					"text": "Cost: $152, 40-packs: 5, 75-packs: 2, Total Cards: 350\nCost: $157, 40-packs: 7, 75-packs: 1, Total Cards: 355\nCost: $162, 40-packs: 9, 75-packs: 0, Total Cards: 360\nCost: $165, 40-packs: 4, 75-packs: 3, Total Cards: 385\n"
				}
			]
		},
		"user": false
	},
	{
		"body": "Use that stock-limited order. The north crew needs 46 kits, the south crew 38, and the west crew 26. Put the packing list on three short lines, then tell me exactly what stays at the desk.",
		"files": [],
		"user": true
	},
	{
		"body": "North crew: 46 kits (138 cards)\nSouth crew: 38 kits (114 cards)\nWest crew: 26 kits (78 cards)\n\nWith 330 cards packed across the 110 kits from your 350-card order, exactly 20 loose spare cards and 0 unopened packs stay at the desk.",
		"files": [],
		"trace": {
			"model": "gemini-4-neon",
			"reasoning_tokens": 1644,
			"steps": [
				{
					"kind": "code",
					"label": "PYTHON",
					"text": "crews = {\n    \"North\": 46,\n    \"South\": 38,\n    \"West\": 26\n}\ntotal_kits = sum(crews.values())\ntotal_cards_needed = sum(k * 3 for k in crews.values())\ntotal_ordered = 5 * 40 + 2 * 75\nleftover = total_ordered - total_cards_needed\n\nprint(f\"Total kits: {total_kits}\")\nfor name, kits in crews.items():\n    print(f\"{name}: {kits} kits, {kits*3} cards\")\nprint(f\"Total needed: {total_cards_needed}\")\nprint(f\"Total ordered: {total_ordered}\")\nprint(f\"Leftover at desk: {leftover}\")\n"
				},
				{
					"kind": "result",
					"label": "OUTCOME_OK",
					"text": "Total kits: 110\nNorth: 46 kits, 138 cards\nSouth: 38 kits, 114 cards\nWest: 26 kits, 78 cards\nTotal needed: 330\nTotal ordered: 350\nLeftover at desk: 20\n"
				}
			]
		},
		"user": false
	},
	{
		"body": "North wants six spare cards in its box and south wants four. West is fine as packed. What should each box label say, and how many loose cards should the desk count?",
		"files": [],
		"user": true
	},
	{
		"body": "North crew box: 46 kits + 6 spare cards (144 cards total)\nSouth crew box: 38 kits + 4 spare cards (118 cards total)\nWest crew box: 26 kits + 0 spare cards (78 cards total)\n\nWith 340 cards packed across the three boxes out of the 350 ordered, the desk should count 10 loose cards remaining.",
		"files": [],
		"trace": {
			"model": "gemini-4-neon",
			"reasoning_tokens": 519,
			"steps": [
				{
					"kind": "code",
					"label": "PYTHON",
					"text": "north_kits, north_spares = 46, 6\nsouth_kits, south_spares = 38, 4\nwest_kits, west_spares = 26, 0\n\nnorth_total = north_kits * 3 + north_spares\nsouth_total = south_kits * 3 + south_spares\nwest_total = west_kits * 3 + west_spares\n\ntotal_packed = north_total + south_total + west_total\ndesk_loose = 350 - total_packed\n\nprint(f\"North: {north_kits} kits, {north_spares} spares, {north_total} cards total\")\nprint(f\"South: {south_kits} kits, {south_spares} spares, {south_total} cards total\")\nprint(f\"West: {west_kits} kits, {west_spares} spares, {west_total} cards total\")\nprint(f\"Total packed: {total_packed}\")\nprint(f\"Desk loose cards: {desk_loose}\")\n"
				},
				{
					"kind": "result",
					"label": "OUTCOME_OK",
					"text": "North: 46 kits, 6 spares, 144 cards total\nSouth: 38 kits, 4 spares, 118 cards total\nWest: 26 kits, 0 spares, 78 cards total\nTotal packed: 340\nDesk loose cards: 10\n"
				}
			]
		},
		"user": false
	},
	{
		"body": "North is splitting its load evenly between two vans. South found three bent cards in the kits, and West’s driver can’t come until tomorrow. What short note would you leave on each box for the packing team?",
		"files": [],
		"user": true
	},
	{
		"body": "North crew — Load 23 kits and 3 spare cards into each van. That’s 72 cards per van.\n\nSouth crew — Replace the 3 bent cards with 3 from the desk. Keep all 4 spares in the box. That leaves 7 good cards at the desk.\n\nWest crew — Set the sealed box of 26 kits aside for tomorrow’s pickup.",
		"files": [],
		"trace": {
			"model": "gemini-4-neon",
			"reasoning_tokens": 1084,
			"steps": []
		},
		"user": false
	}
]

const CANVAS = {
	"title": "Packing Team Box Notes",
	"sections": [
		{
			"heading": "North crew",
			"body": "Load 23 kits and 3 spare cards into each van. That’s 72 cards per van."
		},
		{
			"heading": "South crew",
			"body": "Replace the 3 bent cards with 3 from the desk. Keep all 4 spares in the box. That leaves 7 good cards at the desk."
		},
		{
			"heading": "West crew",
			"body": "Set the sealed box of 26 kits aside for tomorrow’s pickup."
		}
	]
}
