import React, { useCallback } from 'react';
import { Dismiss12Regular } from '@fluentui/react-icons';
import classNames from 'classnames';
import { useSearchFilters } from '@/hooks/useSearchFilters';
import { useMetadataSchemas } from '@/hooks/useMetadataSchemas';
import { ActiveFilterData, FilterType } from '@/types/apiFilters';
import styles from './ActiveFiltersBadges.module.scss';

interface Props {
  className?: string;
}

export const ActiveFiltersBadges: React.FC<Props> = ({ className }) => {
  const searchFilters = useSearchFilters();
  const { data: schemaMap } = useMetadataSchemas();

  const handleRemoveClick = useCallback(
    (e: React.PointerEvent<HTMLButtonElement>) => {
      const type = e.currentTarget.getAttribute('data-type') as FilterType;
      const value = e.currentTarget.value;
      searchFilters.remove({ type, value });
    },
    [searchFilters]
  );

  if (!searchFilters.activeFilters.length) {
    return null;
  }

  function renderFilterBadge(filter: ActiveFilterData) {
    const filterMetadata = searchFilters.metadata[filter.type];
    // Prefer dynamic options from the schema map; fall back to hardcoded options
    const dynamicOptions = schemaMap?.get(filter.type)?.enumValues;
    const options = dynamicOptions ?? filterMetadata.options;
    const optionLabel = options.find((o) => o.value === filter.value)?.label ?? filter.value;

    return (
      <div key={`${filter.type}.${filter.value}`} className={styles.filterBadge}>
        {filterMetadata.label}: <strong>{optionLabel}</strong>
        <button title="Remove" data-type={filter.type} value={filter.value} onClick={handleRemoveClick}>
          <Dismiss12Regular />
        </button>
      </div>
    );
  }

  return (
    <div className={classNames(styles.activeFiltersBadges, className)}>
      <button className={styles.clearBtn} onClick={searchFilters.clear}>
        Clear all
      </button>

      {searchFilters.activeFilters.map(renderFilterBadge)}
    </div>
  );
};

export default React.memo(ActiveFiltersBadges);
