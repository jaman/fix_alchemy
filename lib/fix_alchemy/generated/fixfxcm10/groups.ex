defmodule FixAlchemy.Generated.Fixfxcm10.Groups do
  @moduledoc """
  Generated repeating group parsers from FIX specification.
  """

  alias FixAlchemy.GroupParser

  def parse_fxcm_no_param(fields) do
    spec = %{
      delimiter: :fxcm_param_name,
      fields: MapSet.new([:fxcm_param_name, :fxcm_param_value]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_fxcm_page_id_no(fields) do
    spec = %{
      delimiter: :fxcm_page_id,
      fields: MapSet.new([:fxcm_page_id, :headline]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_lines_of_text(fields) do
    spec = %{
      delimiter: :text,
      fields: MapSet.new([:text, :encoded_text_len, :encoded_text]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_affected_orders(fields) do
    spec = %{
      delimiter: :orig_cl_ord_id,
      fields: MapSet.new([:orig_cl_ord_id, :affected_order_id, :affected_secondary_order_id]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_allocs(fields) do
    spec = %{
      delimiter: :alloc_account,
      fields: MapSet.new([:alloc_account, :alloc_acct_id_source, :alloc_settl_currency, :individual_alloc_id, :no_nested_party_i_ds, :alloc_qty, :nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]),
      nested: [{:no_nested_party_i_ds, %{delimiter: :nested_party_id, fields: MapSet.new([:nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]), nested: [{:no_nested_party_sub_i_ds, %{delimiter: :nested_party_sub_id, fields: MapSet.new([:nested_party_sub_id, :nested_party_sub_id_type]), nested: []}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_alt_md_source(fields) do
    spec = %{
      delimiter: :alt_md_source_id,
      fields: MapSet.new([:alt_md_source_id]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_bid_components(fields) do
    spec = %{
      delimiter: :list_id,
      fields: MapSet.new([:list_id, :side, :trading_session_id, :trading_session_sub_id, :net_gross_ind, :settl_type, :settl_date, :account, :acct_id_source]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_bid_descriptors(fields) do
    spec = %{
      delimiter: :bid_descriptor_type,
      fields: MapSet.new([:bid_descriptor_type, :bid_descriptor, :side_value_ind, :liquidity_value, :liquidity_num_securities, :liquidity_pct_low, :liquidity_pct_high, :efp_tracking_error, :fair_value, :outside_index_pct, :value_of_futures]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_capacities(fields) do
    spec = %{
      delimiter: :order_capacity,
      fields: MapSet.new([:order_capacity, :order_restrictions, :order_capacity_qty]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_clearing_instructions(fields) do
    spec = %{
      delimiter: :clearing_instruction,
      fields: MapSet.new([:clearing_instruction]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_coll_inquiry_qualifier(fields) do
    spec = %{
      delimiter: :coll_inquiry_qualifier,
      fields: MapSet.new([:coll_inquiry_qualifier]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_comp_i_ds(fields) do
    spec = %{
      delimiter: :ref_comp_id,
      fields: MapSet.new([:ref_comp_id, :ref_sub_id, :location_id, :desk_id, :status_value, :status_text]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_cont_amts(fields) do
    spec = %{
      delimiter: :cont_amt_type,
      fields: MapSet.new([:cont_amt_type, :cont_amt_value, :cont_amt_curr]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_contra_brokers(fields) do
    spec = %{
      delimiter: :contra_broker,
      fields: MapSet.new([:contra_broker, :contra_trader, :contra_trade_qty, :contra_trade_time, :contra_leg_ref_id]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_dates(fields) do
    spec = %{
      delimiter: :trade_date,
      fields: MapSet.new([:trade_date, :transact_time]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_distrib_insts(fields) do
    spec = %{
      delimiter: :distrib_payment_method,
      fields: MapSet.new([:distrib_payment_method, :distrib_percentage, :cash_distrib_curr, :cash_distrib_agent_name, :cash_distrib_agent_code, :cash_distrib_agent_acct_number, :cash_distrib_pay_ref, :cash_distrib_agent_acct_name]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_dlvy_inst(fields) do
    spec = %{
      delimiter: :settl_inst_source,
      fields: MapSet.new([:settl_inst_source, :dlvy_inst_type, :no_settl_party_i_ds, :settl_party_id, :settl_party_id_source, :settl_party_role, :no_settl_party_sub_i_ds, :settl_party_sub_id, :settl_party_sub_id_type]),
      nested: [{:no_settl_party_i_ds, %{delimiter: :settl_party_id, fields: MapSet.new([:settl_party_id, :settl_party_id_source, :settl_party_role, :no_settl_party_sub_i_ds, :settl_party_sub_id, :settl_party_sub_id_type]), nested: [{:no_settl_party_sub_i_ds, %{delimiter: :settl_party_sub_id, fields: MapSet.new([:settl_party_sub_id, :settl_party_sub_id_type]), nested: []}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_events(fields) do
    spec = %{
      delimiter: :event_type,
      fields: MapSet.new([:event_type, :event_date, :event_px, :event_text]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_execs(fields) do
    spec = %{
      delimiter: :exec_id,
      fields: MapSet.new([:exec_id]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_ioi_qualifiers(fields) do
    spec = %{
      delimiter: :ioi_qualifier,
      fields: MapSet.new([:ioi_qualifier]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_instr_attrib(fields) do
    spec = %{
      delimiter: :instr_attrib_type,
      fields: MapSet.new([:instr_attrib_type, :instr_attrib_value]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_leg_allocs(fields) do
    spec = %{
      delimiter: :leg_alloc_account,
      fields: MapSet.new([:leg_alloc_account, :leg_individual_alloc_id, :no_nested2_party_i_ds, :leg_alloc_qty, :leg_alloc_acct_id_source, :leg_settl_currency, :nested2_party_id, :nested2_party_id_source, :nested2_party_role, :no_nested2_party_sub_i_ds, :nested2_party_sub_id, :nested2_party_sub_id_type]),
      nested: [{:no_nested2_party_i_ds, %{delimiter: :nested2_party_id, fields: MapSet.new([:nested2_party_id, :nested2_party_id_source, :nested2_party_role, :no_nested2_party_sub_i_ds, :nested2_party_sub_id, :nested2_party_sub_id_type]), nested: [{:no_nested2_party_sub_i_ds, %{delimiter: :nested2_party_sub_id, fields: MapSet.new([:nested2_party_sub_id, :nested2_party_sub_id_type]), nested: []}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_leg_security_alt_id(fields) do
    spec = %{
      delimiter: :leg_security_alt_id,
      fields: MapSet.new([:leg_security_alt_id, :leg_security_alt_id_source]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_leg_stipulations(fields) do
    spec = %{
      delimiter: :leg_stipulation_type,
      fields: MapSet.new([:leg_stipulation_type, :leg_stipulation_value]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_legs(fields) do
    spec = %{
      delimiter: :leg_symbol,
      fields: MapSet.new([:leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_security_alt_id, :leg_security_alt_id_source]),
      nested: [{:no_leg_security_alt_id, %{delimiter: :leg_security_alt_id, fields: MapSet.new([:leg_security_alt_id, :leg_security_alt_id_source]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_md_entries(fields) do
    spec = %{
      delimiter: :md_entry_type,
      fields: MapSet.new([:md_entry_type, :md_entry_px, :currency, :md_entry_size, :md_entry_date, :md_entry_time, :tick_direction, :md_mkt, :trading_session_id, :trading_session_sub_id, :quote_condition, :trade_condition, :md_entry_originator, :location_id, :desk_id, :open_close_settl_flag, :time_in_force, :expire_date, :expire_time, :min_qty, :exec_inst, :seller_days, :order_id, :quote_entry_id, :md_entry_buyer, :md_entry_seller, :number_of_orders, :md_entry_position_no, :scope, :price_delta, :text, :encoded_text_len, :encoded_text, :quote_type]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_md_entry_types(fields) do
    spec = %{
      delimiter: :md_entry_type,
      fields: MapSet.new([:md_entry_type]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_misc_fees(fields) do
    spec = %{
      delimiter: :misc_fee_amt,
      fields: MapSet.new([:misc_fee_amt, :misc_fee_curr, :misc_fee_type, :misc_fee_basis]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_msg_types(fields) do
    spec = %{
      delimiter: :ref_msg_type,
      fields: MapSet.new([:ref_msg_type, :msg_direction]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_nested2_party_i_ds(fields) do
    spec = %{
      delimiter: :nested2_party_id,
      fields: MapSet.new([:nested2_party_id, :nested2_party_id_source, :nested2_party_role, :no_nested2_party_sub_i_ds, :nested2_party_sub_id, :nested2_party_sub_id_type]),
      nested: [{:no_nested2_party_sub_i_ds, %{delimiter: :nested2_party_sub_id, fields: MapSet.new([:nested2_party_sub_id, :nested2_party_sub_id_type]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_nested2_party_sub_i_ds(fields) do
    spec = %{
      delimiter: :nested2_party_sub_id,
      fields: MapSet.new([:nested2_party_sub_id, :nested2_party_sub_id_type]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_nested3_party_i_ds(fields) do
    spec = %{
      delimiter: :nested3_party_id,
      fields: MapSet.new([:nested3_party_id, :nested3_party_id_source, :nested3_party_role, :no_nested3_party_sub_i_ds, :nested3_party_sub_id, :nested3_party_sub_id_type]),
      nested: [{:no_nested3_party_sub_i_ds, %{delimiter: :nested3_party_sub_id, fields: MapSet.new([:nested3_party_sub_id, :nested3_party_sub_id_type]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_nested3_party_sub_i_ds(fields) do
    spec = %{
      delimiter: :nested3_party_sub_id,
      fields: MapSet.new([:nested3_party_sub_id, :nested3_party_sub_id_type]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_nested_party_i_ds(fields) do
    spec = %{
      delimiter: :nested_party_id,
      fields: MapSet.new([:nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]),
      nested: [{:no_nested_party_sub_i_ds, %{delimiter: :nested_party_sub_id, fields: MapSet.new([:nested_party_sub_id, :nested_party_sub_id_type]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_nested_party_sub_i_ds(fields) do
    spec = %{
      delimiter: :nested_party_sub_id,
      fields: MapSet.new([:nested_party_sub_id, :nested_party_sub_id_type]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_orders(fields) do
    spec = %{
      delimiter: :cl_ord_id,
      fields: MapSet.new([:cl_ord_id, :secondary_cl_ord_id, :cum_qty, :ord_status, :working_indicator, :leaves_qty, :cxl_qty, :avg_px, :ord_rej_reason, :text, :encoded_text_len, :encoded_text]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_party_i_ds(fields) do
    spec = %{
      delimiter: :party_id,
      fields: MapSet.new([:party_id, :party_id_source, :party_role, :no_party_sub_i_ds, :party_sub_id, :party_sub_id_type]),
      nested: [{:no_party_sub_i_ds, %{delimiter: :party_sub_id, fields: MapSet.new([:party_sub_id, :party_sub_id_type]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_party_sub_i_ds(fields) do
    spec = %{
      delimiter: :party_sub_id,
      fields: MapSet.new([:party_sub_id, :party_sub_id_type]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_pos_amt(fields) do
    spec = %{
      delimiter: :pos_amt_type,
      fields: MapSet.new([:pos_amt_type, :pos_amt]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_positions(fields) do
    spec = %{
      delimiter: :pos_type,
      fields: MapSet.new([:pos_type, :long_qty, :short_qty, :pos_qty_status, :no_nested_party_i_ds, :nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]),
      nested: [{:no_nested_party_i_ds, %{delimiter: :nested_party_id, fields: MapSet.new([:nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]), nested: [{:no_nested_party_sub_i_ds, %{delimiter: :nested_party_sub_id, fields: MapSet.new([:nested_party_sub_id, :nested_party_sub_id_type]), nested: []}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_quote_entries(fields) do
    spec = %{
      delimiter: :quote_entry_id,
      fields: MapSet.new([:quote_entry_id, :symbol, :symbol_sfx, :security_id, :security_id_source, :no_security_alt_id, :product, :cfi_code, :security_type, :security_sub_type, :maturity_month_year, :maturity_date, :coupon_payment_date, :issue_date, :repo_collateral_security_type, :repurchase_term, :repurchase_rate, :factor, :credit_rating, :instr_registry, :country_of_issue, :state_or_province_of_issue, :locale_of_issue, :redemption_date, :strike_price, :strike_currency, :opt_attribute, :contract_multiplier, :coupon_rate, :security_exchange, :issuer, :encoded_issuer_len, :encoded_issuer, :security_desc, :encoded_security_desc_len, :encoded_security_desc, :pool, :contract_settl_month, :cp_program, :cp_reg_type, :no_events, :dated_date, :interest_accrual_date, :fxcm_sym_id, :fxcm_sym_precision, :fxcm_sym_point_size, :fxcm_sym_sort_order, :fxcm_product_id, :fxcm_sym_margin_ratio, :currency, :round_lot, :fxcm_sym_interest_buy, :fxcm_sym_interest_sell, :fxcm_subscription_status, :fxcm_cond_dist_stop, :fxcm_cond_dist_limit, :fxcm_cond_dist_entry_stop, :fxcm_cond_dist_entry_limit, :fxcm_max_quantity, :fxcm_min_quantity, :fxcm_trading_status, :no_legs, :bid_px, :offer_px, :bid_size, :offer_size, :valid_until_time, :bid_spot_rate, :offer_spot_rate, :bid_forward_points, :offer_forward_points, :mid_px, :bid_yield, :mid_yield, :offer_yield, :transact_time, :trading_session_id, :trading_session_sub_id, :settl_date, :ord_type, :settl_date2, :order_qty2, :bid_forward_points2, :offer_forward_points2, :security_alt_id, :security_alt_id_source, :event_type, :event_date, :event_px, :event_text, :leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_security_alt_id, :leg_security_alt_id_source]),
      nested: [{:no_security_alt_id, %{delimiter: :security_alt_id, fields: MapSet.new([:security_alt_id, :security_alt_id_source]), nested: []}}, {:no_events, %{delimiter: :event_type, fields: MapSet.new([:event_type, :event_date, :event_px, :event_text]), nested: []}}, {:no_legs, %{delimiter: :leg_symbol, fields: MapSet.new([:leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_security_alt_id, :leg_security_alt_id_source]), nested: [{:no_leg_security_alt_id, %{delimiter: :leg_security_alt_id, fields: MapSet.new([:leg_security_alt_id, :leg_security_alt_id_source]), nested: []}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_quote_qualifiers(fields) do
    spec = %{
      delimiter: :quote_qualifier,
      fields: MapSet.new([:quote_qualifier]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_quote_sets(fields) do
    spec = %{
      delimiter: :quote_set_id,
      fields: MapSet.new([:quote_set_id, :underlying_symbol, :underlying_symbol_sfx, :underlying_security_id, :underlying_security_id_source, :no_underlying_security_alt_id, :underlying_product, :underlying_cfi_code, :underlying_security_type, :underlying_security_sub_type, :underlying_maturity_month_year, :underlying_maturity_date, :underlying_coupon_payment_date, :underlying_issue_date, :underlying_repo_collateral_security_type, :underlying_repurchase_term, :underlying_repurchase_rate, :underlying_factor, :underlying_credit_rating, :underlying_instr_registry, :underlying_country_of_issue, :underlying_state_or_province_of_issue, :underlying_locale_of_issue, :underlying_redemption_date, :underlying_strike_price, :underlying_strike_currency, :underlying_opt_attribute, :underlying_contract_multiplier, :underlying_coupon_rate, :underlying_security_exchange, :underlying_issuer, :encoded_underlying_issuer_len, :encoded_underlying_issuer, :underlying_security_desc, :encoded_underlying_security_desc_len, :encoded_underlying_security_desc, :underlying_cp_program, :underlying_cp_reg_type, :underlying_currency, :underlying_qty, :underlying_px, :underlying_dirty_price, :underlying_end_price, :underlying_start_value, :underlying_current_value, :underlying_end_value, :no_underlying_stips, :quote_set_valid_until_time, :tot_no_quote_entries, :last_fragment, :no_quote_entries, :underlying_security_alt_id, :underlying_security_alt_id_source, :underlying_stip_type, :underlying_stip_value, :quote_entry_id, :symbol, :symbol_sfx, :security_id, :security_id_source, :no_security_alt_id, :product, :cfi_code, :security_type, :security_sub_type, :maturity_month_year, :maturity_date, :coupon_payment_date, :issue_date, :repo_collateral_security_type, :repurchase_term, :repurchase_rate, :factor, :credit_rating, :instr_registry, :country_of_issue, :state_or_province_of_issue, :locale_of_issue, :redemption_date, :strike_price, :strike_currency, :opt_attribute, :contract_multiplier, :coupon_rate, :security_exchange, :issuer, :encoded_issuer_len, :encoded_issuer, :security_desc, :encoded_security_desc_len, :encoded_security_desc, :pool, :contract_settl_month, :cp_program, :cp_reg_type, :no_events, :dated_date, :interest_accrual_date, :fxcm_sym_id, :fxcm_sym_precision, :fxcm_sym_point_size, :fxcm_sym_sort_order, :fxcm_product_id, :fxcm_sym_margin_ratio, :currency, :round_lot, :fxcm_sym_interest_buy, :fxcm_sym_interest_sell, :fxcm_subscription_status, :fxcm_cond_dist_stop, :fxcm_cond_dist_limit, :fxcm_cond_dist_entry_stop, :fxcm_cond_dist_entry_limit, :fxcm_max_quantity, :fxcm_min_quantity, :fxcm_trading_status, :no_legs, :bid_px, :offer_px, :bid_size, :offer_size, :valid_until_time, :bid_spot_rate, :offer_spot_rate, :bid_forward_points, :offer_forward_points, :mid_px, :bid_yield, :mid_yield, :offer_yield, :transact_time, :trading_session_id, :trading_session_sub_id, :settl_date, :ord_type, :settl_date2, :order_qty2, :bid_forward_points2, :offer_forward_points2, :security_alt_id, :security_alt_id_source, :event_type, :event_date, :event_px, :event_text, :leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_security_alt_id, :leg_security_alt_id_source]),
      nested: [{:no_underlying_security_alt_id, %{delimiter: :underlying_security_alt_id, fields: MapSet.new([:underlying_security_alt_id, :underlying_security_alt_id_source]), nested: []}}, {:no_underlying_stips, %{delimiter: :underlying_stip_type, fields: MapSet.new([:underlying_stip_type, :underlying_stip_value]), nested: []}}, {:no_quote_entries, %{delimiter: :quote_entry_id, fields: MapSet.new([:quote_entry_id, :symbol, :symbol_sfx, :security_id, :security_id_source, :no_security_alt_id, :product, :cfi_code, :security_type, :security_sub_type, :maturity_month_year, :maturity_date, :coupon_payment_date, :issue_date, :repo_collateral_security_type, :repurchase_term, :repurchase_rate, :factor, :credit_rating, :instr_registry, :country_of_issue, :state_or_province_of_issue, :locale_of_issue, :redemption_date, :strike_price, :strike_currency, :opt_attribute, :contract_multiplier, :coupon_rate, :security_exchange, :issuer, :encoded_issuer_len, :encoded_issuer, :security_desc, :encoded_security_desc_len, :encoded_security_desc, :pool, :contract_settl_month, :cp_program, :cp_reg_type, :no_events, :dated_date, :interest_accrual_date, :fxcm_sym_id, :fxcm_sym_precision, :fxcm_sym_point_size, :fxcm_sym_sort_order, :fxcm_product_id, :fxcm_sym_margin_ratio, :currency, :round_lot, :fxcm_sym_interest_buy, :fxcm_sym_interest_sell, :fxcm_subscription_status, :fxcm_cond_dist_stop, :fxcm_cond_dist_limit, :fxcm_cond_dist_entry_stop, :fxcm_cond_dist_entry_limit, :fxcm_max_quantity, :fxcm_min_quantity, :fxcm_trading_status, :no_legs, :bid_px, :offer_px, :bid_size, :offer_size, :valid_until_time, :bid_spot_rate, :offer_spot_rate, :bid_forward_points, :offer_forward_points, :mid_px, :bid_yield, :mid_yield, :offer_yield, :transact_time, :trading_session_id, :trading_session_sub_id, :settl_date, :ord_type, :settl_date2, :order_qty2, :bid_forward_points2, :offer_forward_points2, :security_alt_id, :security_alt_id_source, :event_type, :event_date, :event_px, :event_text, :leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_security_alt_id, :leg_security_alt_id_source]), nested: [{:no_security_alt_id, %{delimiter: :security_alt_id, fields: MapSet.new([:security_alt_id, :security_alt_id_source]), nested: []}}, {:no_events, %{delimiter: :event_type, fields: MapSet.new([:event_type, :event_date, :event_px, :event_text]), nested: []}}, {:no_legs, %{delimiter: :leg_symbol, fields: MapSet.new([:leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_security_alt_id, :leg_security_alt_id_source]), nested: [{:no_leg_security_alt_id, %{delimiter: :leg_security_alt_id, fields: MapSet.new([:leg_security_alt_id, :leg_security_alt_id_source]), nested: []}}]}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_regist_dtls(fields) do
    spec = %{
      delimiter: :regist_dtls,
      fields: MapSet.new([:regist_dtls, :regist_email, :mailing_dtls, :mailing_inst, :no_nested_party_i_ds, :owner_type, :date_of_birth, :investor_country_of_residence, :nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]),
      nested: [{:no_nested_party_i_ds, %{delimiter: :nested_party_id, fields: MapSet.new([:nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]), nested: [{:no_nested_party_sub_i_ds, %{delimiter: :nested_party_sub_id, fields: MapSet.new([:nested_party_sub_id, :nested_party_sub_id_type]), nested: []}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_related_sym(fields) do
    spec = %{
      delimiter: :symbol,
      fields: MapSet.new([:symbol, :symbol_sfx, :security_id, :security_id_source, :no_security_alt_id, :product, :cfi_code, :security_type, :security_sub_type, :maturity_month_year, :maturity_date, :coupon_payment_date, :issue_date, :repo_collateral_security_type, :repurchase_term, :repurchase_rate, :factor, :credit_rating, :instr_registry, :country_of_issue, :state_or_province_of_issue, :locale_of_issue, :redemption_date, :strike_price, :strike_currency, :opt_attribute, :contract_multiplier, :coupon_rate, :security_exchange, :issuer, :encoded_issuer_len, :encoded_issuer, :security_desc, :encoded_security_desc_len, :encoded_security_desc, :pool, :contract_settl_month, :cp_program, :cp_reg_type, :no_events, :dated_date, :interest_accrual_date, :fxcm_sym_id, :fxcm_sym_precision, :fxcm_sym_point_size, :fxcm_sym_sort_order, :fxcm_product_id, :fxcm_sym_margin_ratio, :currency, :round_lot, :fxcm_sym_interest_buy, :fxcm_sym_interest_sell, :fxcm_subscription_status, :fxcm_cond_dist_stop, :fxcm_cond_dist_limit, :fxcm_cond_dist_entry_stop, :fxcm_cond_dist_entry_limit, :fxcm_max_quantity, :fxcm_min_quantity, :fxcm_trading_status, :agreement_desc, :agreement_id, :agreement_date, :agreement_currency, :termination_type, :start_date, :end_date, :delivery_type, :margin_ratio, :no_underlyings, :prev_close_px, :quote_request_type, :quote_type, :trading_session_id, :trading_session_sub_id, :trade_origination_date, :side, :qty_type, :order_qty, :cash_order_qty, :order_percent, :rounding_direction, :rounding_modulus, :settl_type, :settl_date, :settl_date2, :order_qty2, :no_stipulations, :account, :acct_id_source, :account_type, :no_legs, :no_quote_qualifiers, :quote_price_type, :ord_type, :valid_until_time, :expire_time, :transact_time, :spread, :benchmark_curve_currency, :benchmark_curve_name, :benchmark_curve_point, :benchmark_price, :benchmark_price_type, :benchmark_security_id, :benchmark_security_id_source, :price_type, :price, :price2, :yield_type, :yield, :yield_calc_date, :yield_redemption_date, :yield_redemption_price, :yield_redemption_price_type, :no_party_i_ds, :security_alt_id, :security_alt_id_source, :event_type, :event_date, :event_px, :event_text, :underlying_symbol, :underlying_symbol_sfx, :underlying_security_id, :underlying_security_id_source, :no_underlying_security_alt_id, :underlying_product, :underlying_cfi_code, :underlying_security_type, :underlying_security_sub_type, :underlying_maturity_month_year, :underlying_maturity_date, :underlying_coupon_payment_date, :underlying_issue_date, :underlying_repo_collateral_security_type, :underlying_repurchase_term, :underlying_repurchase_rate, :underlying_factor, :underlying_credit_rating, :underlying_instr_registry, :underlying_country_of_issue, :underlying_state_or_province_of_issue, :underlying_locale_of_issue, :underlying_redemption_date, :underlying_strike_price, :underlying_strike_currency, :underlying_opt_attribute, :underlying_contract_multiplier, :underlying_coupon_rate, :underlying_security_exchange, :underlying_issuer, :encoded_underlying_issuer_len, :encoded_underlying_issuer, :underlying_security_desc, :encoded_underlying_security_desc_len, :encoded_underlying_security_desc, :underlying_cp_program, :underlying_cp_reg_type, :underlying_currency, :underlying_qty, :underlying_px, :underlying_dirty_price, :underlying_end_price, :underlying_start_value, :underlying_current_value, :underlying_end_value, :no_underlying_stips, :underlying_security_alt_id, :underlying_security_alt_id_source, :underlying_stip_type, :underlying_stip_value, :stipulation_type, :stipulation_value, :leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_qty, :leg_swap_type, :leg_settl_type, :leg_settl_date, :no_leg_stipulations, :no_nested_party_i_ds, :leg_benchmark_curve_currency, :leg_benchmark_curve_name, :leg_benchmark_curve_point, :leg_benchmark_price, :leg_benchmark_price_type, :leg_security_alt_id, :leg_security_alt_id_source, :leg_stipulation_type, :leg_stipulation_value, :nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type, :quote_qualifier, :party_id, :party_id_source, :party_role, :no_party_sub_i_ds, :party_sub_id, :party_sub_id_type]),
      nested: [{:no_security_alt_id, %{delimiter: :security_alt_id, fields: MapSet.new([:security_alt_id, :security_alt_id_source]), nested: []}}, {:no_events, %{delimiter: :event_type, fields: MapSet.new([:event_type, :event_date, :event_px, :event_text]), nested: []}}, {:no_underlyings, %{delimiter: :underlying_symbol, fields: MapSet.new([:underlying_symbol, :underlying_symbol_sfx, :underlying_security_id, :underlying_security_id_source, :no_underlying_security_alt_id, :underlying_product, :underlying_cfi_code, :underlying_security_type, :underlying_security_sub_type, :underlying_maturity_month_year, :underlying_maturity_date, :underlying_coupon_payment_date, :underlying_issue_date, :underlying_repo_collateral_security_type, :underlying_repurchase_term, :underlying_repurchase_rate, :underlying_factor, :underlying_credit_rating, :underlying_instr_registry, :underlying_country_of_issue, :underlying_state_or_province_of_issue, :underlying_locale_of_issue, :underlying_redemption_date, :underlying_strike_price, :underlying_strike_currency, :underlying_opt_attribute, :underlying_contract_multiplier, :underlying_coupon_rate, :underlying_security_exchange, :underlying_issuer, :encoded_underlying_issuer_len, :encoded_underlying_issuer, :underlying_security_desc, :encoded_underlying_security_desc_len, :encoded_underlying_security_desc, :underlying_cp_program, :underlying_cp_reg_type, :underlying_currency, :underlying_qty, :underlying_px, :underlying_dirty_price, :underlying_end_price, :underlying_start_value, :underlying_current_value, :underlying_end_value, :no_underlying_stips, :underlying_security_alt_id, :underlying_security_alt_id_source, :underlying_stip_type, :underlying_stip_value]), nested: [{:no_underlying_security_alt_id, %{delimiter: :underlying_security_alt_id, fields: MapSet.new([:underlying_security_alt_id, :underlying_security_alt_id_source]), nested: []}}, {:no_underlying_stips, %{delimiter: :underlying_stip_type, fields: MapSet.new([:underlying_stip_type, :underlying_stip_value]), nested: []}}]}}, {:no_stipulations, %{delimiter: :stipulation_type, fields: MapSet.new([:stipulation_type, :stipulation_value]), nested: []}}, {:no_legs, %{delimiter: :leg_symbol, fields: MapSet.new([:leg_symbol, :leg_symbol_sfx, :leg_security_id, :leg_security_id_source, :no_leg_security_alt_id, :leg_product, :leg_cfi_code, :leg_security_type, :leg_security_sub_type, :leg_maturity_month_year, :leg_maturity_date, :leg_coupon_payment_date, :leg_issue_date, :leg_repo_collateral_security_type, :leg_repurchase_term, :leg_repurchase_rate, :leg_factor, :leg_credit_rating, :leg_instr_registry, :leg_country_of_issue, :leg_state_or_province_of_issue, :leg_locale_of_issue, :leg_redemption_date, :leg_strike_price, :leg_strike_currency, :leg_opt_attribute, :leg_contract_multiplier, :leg_coupon_rate, :leg_security_exchange, :leg_issuer, :encoded_leg_issuer_len, :encoded_leg_issuer, :leg_security_desc, :encoded_leg_security_desc_len, :encoded_leg_security_desc, :leg_ratio_qty, :leg_side, :leg_currency, :leg_pool, :leg_dated_date, :leg_contract_settl_month, :leg_interest_accrual_date, :leg_qty, :leg_swap_type, :leg_settl_type, :leg_settl_date, :no_leg_stipulations, :no_nested_party_i_ds, :leg_benchmark_curve_currency, :leg_benchmark_curve_name, :leg_benchmark_curve_point, :leg_benchmark_price, :leg_benchmark_price_type, :leg_security_alt_id, :leg_security_alt_id_source, :leg_stipulation_type, :leg_stipulation_value, :nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]), nested: [{:no_leg_security_alt_id, %{delimiter: :leg_security_alt_id, fields: MapSet.new([:leg_security_alt_id, :leg_security_alt_id_source]), nested: []}}, {:no_leg_stipulations, %{delimiter: :leg_stipulation_type, fields: MapSet.new([:leg_stipulation_type, :leg_stipulation_value]), nested: []}}, {:no_nested_party_i_ds, %{delimiter: :nested_party_id, fields: MapSet.new([:nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]), nested: [{:no_nested_party_sub_i_ds, %{delimiter: :nested_party_sub_id, fields: MapSet.new([:nested_party_sub_id, :nested_party_sub_id_type]), nested: []}}]}}]}}, {:no_quote_qualifiers, %{delimiter: :quote_qualifier, fields: MapSet.new([:quote_qualifier]), nested: []}}, {:no_party_i_ds, %{delimiter: :party_id, fields: MapSet.new([:party_id, :party_id_source, :party_role, :no_party_sub_i_ds, :party_sub_id, :party_sub_id_type]), nested: [{:no_party_sub_i_ds, %{delimiter: :party_sub_id, fields: MapSet.new([:party_sub_id, :party_sub_id_type]), nested: []}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_routing_i_ds(fields) do
    spec = %{
      delimiter: :routing_type,
      fields: MapSet.new([:routing_type, :routing_id]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_security_alt_id(fields) do
    spec = %{
      delimiter: :security_alt_id,
      fields: MapSet.new([:security_alt_id, :security_alt_id_source]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_security_types(fields) do
    spec = %{
      delimiter: :security_type,
      fields: MapSet.new([:security_type, :security_sub_type, :product, :cfi_code]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_settl_inst(fields) do
    spec = %{
      delimiter: :settl_inst_id,
      fields: MapSet.new([:settl_inst_id, :settl_inst_trans_type, :settl_inst_ref_id, :no_party_i_ds, :side, :product, :security_type, :cfi_code, :effective_time, :expire_time, :last_update_time, :settl_delivery_type, :stand_inst_db_type, :stand_inst_db_name, :stand_inst_db_id, :no_dlvy_inst, :payment_method, :payment_ref, :card_holder_name, :card_number, :card_start_date, :card_exp_date, :card_iss_num, :payment_date, :payment_remitter_id, :party_id, :party_id_source, :party_role, :no_party_sub_i_ds, :party_sub_id, :party_sub_id_type, :settl_inst_source, :dlvy_inst_type, :no_settl_party_i_ds, :settl_party_id, :settl_party_id_source, :settl_party_role, :no_settl_party_sub_i_ds, :settl_party_sub_id, :settl_party_sub_id_type]),
      nested: [{:no_party_i_ds, %{delimiter: :party_id, fields: MapSet.new([:party_id, :party_id_source, :party_role, :no_party_sub_i_ds, :party_sub_id, :party_sub_id_type]), nested: [{:no_party_sub_i_ds, %{delimiter: :party_sub_id, fields: MapSet.new([:party_sub_id, :party_sub_id_type]), nested: []}}]}}, {:no_dlvy_inst, %{delimiter: :settl_inst_source, fields: MapSet.new([:settl_inst_source, :dlvy_inst_type, :no_settl_party_i_ds, :settl_party_id, :settl_party_id_source, :settl_party_role, :no_settl_party_sub_i_ds, :settl_party_sub_id, :settl_party_sub_id_type]), nested: [{:no_settl_party_i_ds, %{delimiter: :settl_party_id, fields: MapSet.new([:settl_party_id, :settl_party_id_source, :settl_party_role, :no_settl_party_sub_i_ds, :settl_party_sub_id, :settl_party_sub_id_type]), nested: [{:no_settl_party_sub_i_ds, %{delimiter: :settl_party_sub_id, fields: MapSet.new([:settl_party_sub_id, :settl_party_sub_id_type]), nested: []}}]}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_settl_party_i_ds(fields) do
    spec = %{
      delimiter: :settl_party_id,
      fields: MapSet.new([:settl_party_id, :settl_party_id_source, :settl_party_role, :no_settl_party_sub_i_ds, :settl_party_sub_id, :settl_party_sub_id_type]),
      nested: [{:no_settl_party_sub_i_ds, %{delimiter: :settl_party_sub_id, fields: MapSet.new([:settl_party_sub_id, :settl_party_sub_id_type]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_settl_party_sub_i_ds(fields) do
    spec = %{
      delimiter: :settl_party_sub_id,
      fields: MapSet.new([:settl_party_sub_id, :settl_party_sub_id_type]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_sides(fields) do
    spec = %{
      delimiter: :side,
      fields: MapSet.new([:side, :orig_cl_ord_id, :cl_ord_id, :secondary_cl_ord_id, :cl_ord_link_id, :orig_ord_mod_time, :no_party_i_ds, :trade_origination_date, :trade_date, :account, :acct_id_source, :account_type, :day_booking_inst, :booking_unit, :prealloc_method, :alloc_id, :no_allocs, :qty_type, :order_qty, :cash_order_qty, :order_percent, :rounding_direction, :rounding_modulus, :commission, :comm_type, :comm_currency, :fund_renew_waiv, :order_capacity, :order_restrictions, :cust_order_capacity, :forex_req, :settl_currency, :booking_type, :text, :encoded_text_len, :encoded_text, :position_effect, :covered_or_uncovered, :cash_margin, :clearing_fee_indicator, :solicited_flag, :side_compliance_id, :party_id, :party_id_source, :party_role, :no_party_sub_i_ds, :party_sub_id, :party_sub_id_type, :alloc_account, :alloc_acct_id_source, :alloc_settl_currency, :individual_alloc_id, :no_nested_party_i_ds, :alloc_qty, :nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]),
      nested: [{:no_party_i_ds, %{delimiter: :party_id, fields: MapSet.new([:party_id, :party_id_source, :party_role, :no_party_sub_i_ds, :party_sub_id, :party_sub_id_type]), nested: [{:no_party_sub_i_ds, %{delimiter: :party_sub_id, fields: MapSet.new([:party_sub_id, :party_sub_id_type]), nested: []}}]}}, {:no_allocs, %{delimiter: :alloc_account, fields: MapSet.new([:alloc_account, :alloc_acct_id_source, :alloc_settl_currency, :individual_alloc_id, :no_nested_party_i_ds, :alloc_qty, :nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]), nested: [{:no_nested_party_i_ds, %{delimiter: :nested_party_id, fields: MapSet.new([:nested_party_id, :nested_party_id_source, :nested_party_role, :no_nested_party_sub_i_ds, :nested_party_sub_id, :nested_party_sub_id_type]), nested: [{:no_nested_party_sub_i_ds, %{delimiter: :nested_party_sub_id, fields: MapSet.new([:nested_party_sub_id, :nested_party_sub_id_type]), nested: []}}]}}]}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_stipulations(fields) do
    spec = %{
      delimiter: :stipulation_type,
      fields: MapSet.new([:stipulation_type, :stipulation_value]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_strikes(fields) do
    spec = %{
      delimiter: :symbol,
      fields: MapSet.new([:symbol, :symbol_sfx, :security_id, :security_id_source, :no_security_alt_id, :product, :cfi_code, :security_type, :security_sub_type, :maturity_month_year, :maturity_date, :coupon_payment_date, :issue_date, :repo_collateral_security_type, :repurchase_term, :repurchase_rate, :factor, :credit_rating, :instr_registry, :country_of_issue, :state_or_province_of_issue, :locale_of_issue, :redemption_date, :strike_price, :strike_currency, :opt_attribute, :contract_multiplier, :coupon_rate, :security_exchange, :issuer, :encoded_issuer_len, :encoded_issuer, :security_desc, :encoded_security_desc_len, :encoded_security_desc, :pool, :contract_settl_month, :cp_program, :cp_reg_type, :no_events, :dated_date, :interest_accrual_date, :fxcm_sym_id, :fxcm_sym_precision, :fxcm_sym_point_size, :fxcm_sym_sort_order, :fxcm_product_id, :fxcm_sym_margin_ratio, :currency, :round_lot, :fxcm_sym_interest_buy, :fxcm_sym_interest_sell, :fxcm_subscription_status, :fxcm_cond_dist_stop, :fxcm_cond_dist_limit, :fxcm_cond_dist_entry_stop, :fxcm_cond_dist_entry_limit, :fxcm_max_quantity, :fxcm_min_quantity, :fxcm_trading_status, :security_alt_id, :security_alt_id_source, :event_type, :event_date, :event_px, :event_text]),
      nested: [{:no_security_alt_id, %{delimiter: :security_alt_id, fields: MapSet.new([:security_alt_id, :security_alt_id_source]), nested: []}}, {:no_events, %{delimiter: :event_type, fields: MapSet.new([:event_type, :event_date, :event_px, :event_text]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_trades(fields) do
    spec = %{
      delimiter: :trade_report_id,
      fields: MapSet.new([:trade_report_id, :secondary_trade_report_id]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_trading_sessions(fields) do
    spec = %{
      delimiter: :trading_session_id,
      fields: MapSet.new([:trading_session_id, :trading_session_sub_id]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_trd_reg_timestamps(fields) do
    spec = %{
      delimiter: :trd_reg_timestamp,
      fields: MapSet.new([:trd_reg_timestamp, :trd_reg_timestamp_type, :trd_reg_timestamp_origin]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_underlying_security_alt_id(fields) do
    spec = %{
      delimiter: :underlying_security_alt_id,
      fields: MapSet.new([:underlying_security_alt_id, :underlying_security_alt_id_source]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_underlying_stips(fields) do
    spec = %{
      delimiter: :underlying_stip_type,
      fields: MapSet.new([:underlying_stip_type, :underlying_stip_value]),
      nested: []
    }

    GroupParser.parse(fields, spec)
  end


  def parse_no_underlyings(fields) do
    spec = %{
      delimiter: :underlying_symbol,
      fields: MapSet.new([:underlying_symbol, :underlying_symbol_sfx, :underlying_security_id, :underlying_security_id_source, :no_underlying_security_alt_id, :underlying_product, :underlying_cfi_code, :underlying_security_type, :underlying_security_sub_type, :underlying_maturity_month_year, :underlying_maturity_date, :underlying_coupon_payment_date, :underlying_issue_date, :underlying_repo_collateral_security_type, :underlying_repurchase_term, :underlying_repurchase_rate, :underlying_factor, :underlying_credit_rating, :underlying_instr_registry, :underlying_country_of_issue, :underlying_state_or_province_of_issue, :underlying_locale_of_issue, :underlying_redemption_date, :underlying_strike_price, :underlying_strike_currency, :underlying_opt_attribute, :underlying_contract_multiplier, :underlying_coupon_rate, :underlying_security_exchange, :underlying_issuer, :encoded_underlying_issuer_len, :encoded_underlying_issuer, :underlying_security_desc, :encoded_underlying_security_desc_len, :encoded_underlying_security_desc, :underlying_cp_program, :underlying_cp_reg_type, :underlying_currency, :underlying_qty, :underlying_px, :underlying_dirty_price, :underlying_end_price, :underlying_start_value, :underlying_current_value, :underlying_end_value, :no_underlying_stips, :underlying_security_alt_id, :underlying_security_alt_id_source, :underlying_stip_type, :underlying_stip_value]),
      nested: [{:no_underlying_security_alt_id, %{delimiter: :underlying_security_alt_id, fields: MapSet.new([:underlying_security_alt_id, :underlying_security_alt_id_source]), nested: []}}, {:no_underlying_stips, %{delimiter: :underlying_stip_type, fields: MapSet.new([:underlying_stip_type, :underlying_stip_value]), nested: []}}]
    }

    GroupParser.parse(fields, spec)
  end

end
