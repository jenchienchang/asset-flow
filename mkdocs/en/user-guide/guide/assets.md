# Assets

Assets represent individual investments in your portfolio — stocks, bonds, ETFs, crypto, cash accounts, or anything else you want to track. Each asset belongs to a category, is associated with a platform, and has a currency.

## Asset List

The left side of the Assets view shows all your assets. You can toggle between two grouping modes using the button in the toolbar:

- **By Platform** — groups assets under the broker or service where they're held.
- **By Category** — groups assets by their investment category.

Each row shows:

- Asset name
- Platform
- Category
- Latest value (with a currency badge if the asset isn't in your main currency)
- Share of the full portfolio next to the value, when exchange rates are available and the portfolio total is positive

Right-click an asset for a context menu. The **Delete** option is only available if the asset has no values recorded in any snapshot.

![Asset list](../../assets/images/asset-list.png)

### Hiding stale assets

Hover over the toolbar’s filter icon (three lines of decreasing length) to see **Hide Stale Assets**. When it's active (the default), assets that are missing from your most recent snapshot are hidden, keeping the list focused on your current portfolio. Click the button to bring closed positions and assets you no longer hold back into view. Your choice is remembered across app launches and when you switch to other views.

!!! note

    A "stale" asset is one with no value in the latest snapshot. Its row would otherwise show an em dash (—) where the value normally appears.

## Asset Groups

Choose **New Asset Group** from the Assets toolbar and give it a name. Open the group from **Asset Groups** and use **Add or Move Holdings** to select existing holdings. Use the **Add Holdings** tab to add an ungrouped holding, or the **Move Holdings** tab to move one from another group. Each row shows its platform, and move rows also show the current group. Use the remove button on a member row to make that holding ungrouped.

The group row shows its latest value and its share of the full portfolio when available. Group detail shows each member’s contribution and a value history chart and table in your display currency. Changes to membership recalculate the full history. Toggle **Hide Grouped Assets** to hide standalone rows for group members. Group rows stay visible, including empty groups. You can rename or delete a group from **Edit Group**. Deleting a group preserves its holdings and their snapshot history.

## Asset Detail

Select an asset to see its full detail on the right side.

### Properties

All properties are editable directly in the detail view:

- **Name** — the display name for the asset.
- **Platform** — choose from existing platforms or create a new one inline.
- **Category** — choose from existing categories or create a new one inline.
- **Currency** — select from the list of supported currencies.

### Value History

The value history section shows how the asset's value has changed over time.

- **Time range selector** — choose from **All**, **1Y**, **3M**, or **1M** to zoom in on a specific period.
- **Line chart** — starts at the asset's first saved balance, including a saved zero. If a later snapshot omits the asset, the chart plots zero and identifies it in the tooltip. Dates without a snapshot have no point.
- **Show Converted Value** toggle — appears when the asset currency differs from your display currency. Recorded values need usable rates to appear in converted mode. Omitted assets still plot as zero.
- **Missing exchange rates** — when some converted points are available, missing-rate dates have dashed markers and split the line. A warning shows the number of affected dates and opens their list. If no values can be converted in the selected period, an unavailable message replaces the chart.
- **Value history table** — lists every recorded value with Date and Market Value, plus Converted Value when the currencies differ. An unavailable conversion appears as an em dash. Double-click or right-click a row to edit the value for that snapshot.

![Asset detail](../../assets/images/asset-detail.png)

### Portfolio Share

This chart shows how much of the entire portfolio the asset represents from its first saved balance onward. Use its time range selector to zoom in and hover over a point to see its date and percentage.

If a snapshot omits the asset, the chart plots 0% when the converted portfolio total is available and positive. The tooltip identifies the zero as an omitted balance. Unavailable shares break the line and have dashed markers when there are points to plot. If no shares in the selected period can be calculated, the chart lists the affected snapshot dates.

## Deleting Assets

Assets can only be deleted when they have **no values in any snapshot**. If the asset still has recorded values, the delete button will be disabled with an explanation.

To fully remove an asset:

1. Remove it from every snapshot where it appears (right-click the asset in each snapshot's breakdown and select **Remove**).
1. Once the asset has no snapshot values, you can delete it from the asset list.

!!! note

    Assets are typically created through CSV import or by adding them to a snapshot. You don't need to create assets separately — they're created on the fly when you first add them to a snapshot.

## See also

- [Snapshots](snapshots.md): Manage snapshots and edit asset values
- [Categories](categories.md): Organize assets into groups
- [Platforms](platforms.md): Manage the platforms where your assets are held
- [Import CSV](import-csv.md): Bulk-import assets and values from a spreadsheet
