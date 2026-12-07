<?php

namespace App\Models;

use Illuminate\Database\Eloquent\Attributes\Fillable;
use Illuminate\Database\Eloquent\Factories\HasFactory;
use Illuminate\Database\Eloquent\Model;
use Illuminate\Database\Eloquent\Relations\BelongsTo;

#[Fillable(['checklist_id', 'item_name', 'total_quantity'])]
class MasterChecklistItem extends Model
{
    use HasFactory;

    /**
     * Get the master checklist associated with this aggregated item.
     *
     * @return BelongsTo<MasterChecklist, $this>
     */
    public function checklist(): BelongsTo
    {
        return $this->belongsTo(MasterChecklist::class, 'checklist_id');
    }
}
