//! Proc macros for the modular host API.
//!
//! - `#[derive(HostType)]` — serde↔Lua table conversions
//! - `#[derive(HostUserData)]` — marker (methods via `#[host_userdata]`)
//! - `#[host_module(id = "...")]` on traits — strips `#[lua]`, generates gated `api_entry`
//! - `#[host_userdata]` on inherent impls — generates `mlua::UserData`

use proc_macro::TokenStream;
use quote::{format_ident, quote};
use syn::{
    parse_macro_input, Attribute, FnArg, Ident, ImplItem, ItemImpl, ItemTrait,
    LitStr, Pat, ReturnType, TraitItem, Type,
};

/// Derive Lua table conversions via mlua serde helpers.
#[proc_macro_derive(HostType)]
pub fn derive_host_type(input: TokenStream) -> TokenStream {
    let input = parse_macro_input!(input as syn::DeriveInput);
    let name = &input.ident;
    let (impl_generics, ty_generics, where_clause) = input.generics.split_for_impl();

    let expanded = quote! {
        impl #impl_generics ::fluau::mlua::FromLua for #name #ty_generics #where_clause {
            fn from_lua(
                value: ::fluau::mlua::Value,
                lua: &::fluau::mlua::Lua,
            ) -> ::fluau::mlua::Result<Self> {
                use ::fluau::mlua::LuaSerdeExt;
                lua.from_value(value)
            }
        }

        impl #impl_generics ::fluau::mlua::IntoLua for #name #ty_generics #where_clause {
            fn into_lua(self, lua: &::fluau::mlua::Lua) -> ::fluau::mlua::Result<::fluau::mlua::Value> {
                use ::fluau::mlua::LuaSerdeExt;
                lua.to_value(&self)
            }
        }
    };
    expanded.into()
}

/// Marker derive for userdata types (methods come from `#[host_userdata]`).
#[proc_macro_derive(HostUserData)]
pub fn derive_host_userdata(input: TokenStream) -> TokenStream {
    let input = parse_macro_input!(input as syn::DeriveInput);
    let _name = &input.ident;
    // Marker only — UserData impl is emitted by #[host_userdata].
    quote! {}.into()
}

/// Annotate a host module trait. Generates a PermissionGate-guarded `api_entry`.
///
/// ```ignore
/// #[host_module(id = "db", summary = "…")]
/// pub trait HostDb {
///     #[lua(name = "get")]
///     fn get(&self, key: String) -> Option<String>;
/// }
/// // host_db_api_entry().intent("get", …)
/// ```
///
/// Dotted ids (`data.sql`) nest under `host` with get-or-create parents.
#[proc_macro_attribute]
pub fn host_module(attr: TokenStream, item: TokenStream) -> TokenStream {
    let args = parse_macro_input!(attr as HostModuleArgs);
    let mut trait_item = parse_macro_input!(item as ItemTrait);
    let id = args.id;
    let summary = args.summary.unwrap_or_default();
    let trait_name = trait_item.ident.clone();
    let id_const = format_ident!("{}_ID", trait_name.to_string().to_uppercase());
    let summary_const = format_ident!("{}_SUMMARY", trait_name.to_string().to_uppercase());

    let mut install_bindings = Vec::new();

    for item in &mut trait_item.items {
        let TraitItem::Fn(method) = item else { continue };
        let lua_name = take_lua_name(&mut method.attrs)
            .unwrap_or_else(|| method.sig.ident.to_string());
        let rust_name = &method.sig.ident;
        let binding =
            generate_trait_method_binding(&trait_name, &id, &lua_name, rust_name, &method.sig);
        install_bindings.push(binding);
    }

    let segments: Vec<&str> = id.split('.').filter(|s| !s.is_empty()).collect();
    if segments.is_empty() {
        return syn::Error::new(
            proc_macro2::Span::call_site(),
            "host_module id must contain at least one path segment",
        )
        .to_compile_error()
        .into();
    }
    let last = segments[segments.len() - 1];
    let parents = &segments[..segments.len() - 1];

    let walk_parents = parents.iter().map(|seg| {
        quote! {
            {
                let __next: ::fluau::mlua::Value = __cur.get(#seg)?;
                __cur = match __next {
                    ::fluau::mlua::Value::Table(__t) => __t,
                    ::fluau::mlua::Value::Nil => {
                        let __t = lua.create_table()?;
                        __cur.set(#seg, __t.clone())?;
                        __t
                    }
                    _ => {
                        return ::std::result::Result::Err(::fluau::mlua::Error::runtime(
                            ::std::format!(
                                "host.{} conflict: intermediate {:?} is not a table",
                                #id,
                                #seg
                            ),
                        ));
                    }
                };
            }
        }
    });

    // Free fn (not a trait method): install lives here so `Host` is concrete and
    // every Lua binding can `PermissionGate::require` before the trait method.
    let entry_fn_name = format_ident!("{}_api_entry", to_snake_case(&trait_name.to_string()));

    TokenStream::from(quote! {
        #trait_item

        /// Host API id (manifest / grant key / Lua path under `host`).
        pub const #id_const: &str = #id;
        /// Short summary for grant UI.
        pub const #summary_const: &str = #summary;

        /// Build a [`::fluau::HostApiEntry`] for [`#trait_name`] (chain `.intent` / `.constraint` / …).
        ///
        /// Framework entry gate: every Lua binding calls
        /// [`PermissionGate::require`](::fluau::PermissionGate::require) for this
        /// module id before the trait method runs.
        pub fn #entry_fn_name() -> ::fluau::HostApiEntry {
            fn install(
                root: &::fluau::mlua::Table,
                host: ::fluau::Host,
                lua: &::fluau::mlua::Lua,
            ) -> ::fluau::mlua::Result<()> {
                let __mod = lua.create_table()?;
                #(#install_bindings)*
                let mut __cur = root.clone();
                #(#walk_parents)*
                __cur.set(#last, __mod)?;
                Ok(())
            }
            ::fluau::HostApiEntry::new(#id_const, #summary_const, install)
        }
    })
}

fn to_snake_case(name: &str) -> String {
    let mut out = String::new();
    for (i, ch) in name.chars().enumerate() {
        if ch.is_uppercase() {
            if i > 0 {
                out.push('_');
            }
            out.extend(ch.to_lowercase());
        } else {
            out.push(ch);
        }
    }
    out
}

/// Annotate an inherent impl to expose methods as mlua UserData.
#[proc_macro_attribute]
pub fn host_userdata(_attr: TokenStream, item: TokenStream) -> TokenStream {
    let mut impl_item = parse_macro_input!(item as ItemImpl);
    let self_ty = &impl_item.self_ty;

    let mut method_regs = Vec::new();
    for item in &mut impl_item.items {
        let ImplItem::Fn(method) = item else { continue };
        let Some(lua_name) = take_lua_name(&mut method.attrs) else {
            continue;
        };
        let rust_name = &method.sig.ident;
        method_regs.push(generate_userdata_method(&lua_name, rust_name, &method.sig));
    }

    let userdata_impl = quote! {
        impl ::fluau::mlua::UserData for #self_ty {
            fn add_methods<M: ::fluau::mlua::UserDataMethods<Self>>(methods: &mut M) {
                #(#method_regs)*
            }
        }
    };

    TokenStream::from(quote! {
        #impl_item
        #userdata_impl
    })
}

struct HostModuleArgs {
    id: String,
    summary: Option<String>,
}

impl syn::parse::Parse for HostModuleArgs {
    fn parse(input: syn::parse::ParseStream) -> syn::Result<Self> {
        let mut id = None;
        let mut summary = None;
        while !input.is_empty() {
            let ident: Ident = input.parse()?;
            input.parse::<syn::Token![=]>()?;
            if ident == "id" {
                let lit: LitStr = input.parse()?;
                id = Some(lit.value());
            } else if ident == "summary" {
                let lit: LitStr = input.parse()?;
                summary = Some(lit.value());
            } else if ident == "path" || ident == "permission" {
                return Err(syn::Error::new(
                    ident.span(),
                    "host_module no longer accepts path/permission; use id = \"...\" (grants + Lua path)",
                ));
            } else {
                return Err(syn::Error::new(ident.span(), "unknown host_module arg"));
            }
            if input.peek(syn::Token![,]) {
                input.parse::<syn::Token![,]>()?;
            }
        }
        Ok(HostModuleArgs {
            id: id.ok_or_else(|| input.error("host_module requires id = \"...\""))?,
            summary,
        })
    }
}

fn take_lua_name(attrs: &mut Vec<Attribute>) -> Option<String> {
    let mut name = None;
    attrs.retain(|attr| {
        if !attr.path().is_ident("lua") {
            return true;
        }
        let mut n = None;
        let _ = attr.parse_nested_meta(|meta| {
            if meta.path.is_ident("name") {
                let value = meta.value()?;
                let lit: LitStr = value.parse()?;
                n = Some(lit.value());
            }
            Ok(())
        });
        if n.is_some() {
            name = n;
        }
        false // strip #[lua]
    });
    name
}

fn generate_trait_method_binding(
    trait_name: &Ident,
    module_id: &str,
    lua_name: &str,
    rust_name: &Ident,
    sig: &syn::Signature,
) -> proc_macro2::TokenStream {
    let args = non_self_args(sig);
    let ret_wrap = wrap_return(&sig.output, quote! { __ret });
    let gate = quote! {
        ::fluau::PermissionGate::require(__host.plugin_id.as_ref(), #module_id)
            .map_err(::fluau::mlua::Error::runtime)?;
    };
    let call = if args.is_empty() {
        quote! { <::fluau::Host as #trait_name>::#rust_name(&__host) }
    } else if args.len() == 1 {
        quote! { <::fluau::Host as #trait_name>::#rust_name(&__host, __arg) }
    } else {
        let idents: Vec<Ident> = (0..args.len())
            .map(|i| format_ident!("__a{i}"))
            .collect();
        quote! { <::fluau::Host as #trait_name>::#rust_name(&__host, #(#idents),*) }
    };

    if args.is_empty() {
        quote! {
            {
                let __host = host.clone();
                // Param must be named `lua` — wrap_return uses it for IntoLua.
                __mod.set(#lua_name, lua.create_function(move |lua, ()| {
                    #gate
                    let __ret = #call;
                    #ret_wrap
                })?)?;
            }
        }
    } else if args.len() == 1 {
        let (pat, ty) = &args[0];
        let _ = pat;
        quote! {
            {
                let __host = host.clone();
                __mod.set(#lua_name, lua.create_function(move |lua, __arg: #ty| {
                    #gate
                    let __ret = #call;
                    #ret_wrap
                })?)?;
            }
        }
    } else {
        let tys: Vec<&Type> = args.iter().map(|(_, t)| t).collect();
        let idents: Vec<Ident> = (0..args.len())
            .map(|i| format_ident!("__a{i}"))
            .collect();
        let tuple_pat = quote! { (#(#idents),*) };
        let tuple_ty = quote! { (#(#tys),*) };
        quote! {
            {
                let __host = host.clone();
                __mod.set(#lua_name, lua.create_function(move |lua, #tuple_pat: #tuple_ty| {
                    #gate
                    let __ret = #call;
                    #ret_wrap
                })?)?;
            }
        }
    }
}

fn generate_userdata_method(
    lua_name: &str,
    rust_name: &Ident,
    sig: &syn::Signature,
) -> proc_macro2::TokenStream {
    let args = non_self_args(sig);
    let ret_wrap = wrap_return(&sig.output, quote! { __ret });

    if args.is_empty() {
        quote! {
            methods.add_method(#lua_name, |lua, this, ()| {
                let __ret = this.#rust_name();
                #ret_wrap
            });
        }
    } else if args.len() == 1 {
        let ty = &args[0].1;
        quote! {
            methods.add_method(#lua_name, |lua, this, __arg: #ty| {
                let __ret = this.#rust_name(__arg);
                #ret_wrap
            });
        }
    } else {
        let tys: Vec<&Type> = args.iter().map(|(_, t)| t).collect();
        let idents: Vec<Ident> = (0..args.len())
            .map(|i| format_ident!("__a{i}"))
            .collect();
        let tuple_pat = quote! { (#(#idents),*) };
        let tuple_ty = quote! { (#(#tys),*) };
        quote! {
            methods.add_method(#lua_name, |lua, this, #tuple_pat: #tuple_ty| {
                let __ret = this.#rust_name(#(#idents),*);
                #ret_wrap
            });
        }
    }
}

fn non_self_args(sig: &syn::Signature) -> Vec<(Ident, Type)> {
    let mut out = Vec::new();
    for arg in &sig.inputs {
        match arg {
            FnArg::Receiver(_) => {}
            FnArg::Typed(pt) => {
                let ident = match &*pt.pat {
                    Pat::Ident(id) => id.ident.clone(),
                    _ => format_ident!("arg{}", out.len()),
                };
                out.push((ident, (*pt.ty).clone()));
            }
        }
    }
    out
}

fn wrap_return(output: &ReturnType, ret_expr: proc_macro2::TokenStream) -> proc_macro2::TokenStream {
    match output {
        ReturnType::Default => quote! {
            let _ = #ret_expr;
            Ok(())
        },
        ReturnType::Type(_, ty) => {
            if is_result_unit(ty) {
                quote! {
                    match #ret_expr {
                        ::std::result::Result::Ok(()) => Ok(()),
                        ::std::result::Result::Err(e) => {
                            ::std::result::Result::Err(::fluau::mlua::Error::runtime(e))
                        }
                    }
                }
            } else if is_result_type(ty) {
                quote! {
                    match #ret_expr {
                        ::std::result::Result::Ok(v) => ::fluau::mlua::IntoLua::into_lua(v, lua),
                        ::std::result::Result::Err(e) => {
                            ::std::result::Result::Err(::fluau::mlua::Error::runtime(e))
                        }
                    }
                }
            } else if is_unit_type(ty) {
                quote! {
                    let _ = #ret_expr;
                    Ok(())
                }
            } else {
                quote! {
                    let __v = #ret_expr;
                    ::fluau::mlua::IntoLua::into_lua(__v, lua)
                }
            }
        }
    }
}

fn is_result_type(ty: &Type) -> bool {
    match ty {
        Type::Path(p) => p
            .path
            .segments
            .last()
            .map(|s| s.ident == "Result")
            .unwrap_or(false),
        _ => false,
    }
}

fn is_result_unit(ty: &Type) -> bool {
    let Type::Path(p) = ty else {
        return false;
    };
    let Some(seg) = p.path.segments.last() else {
        return false;
    };
    if seg.ident != "Result" {
        return false;
    }
    let syn::PathArguments::AngleBracketed(args) = &seg.arguments else {
        return false;
    };
    let mut tys = args.args.iter().filter_map(|a| match a {
        syn::GenericArgument::Type(t) => Some(t),
        _ => None,
    });
    matches!(tys.next(), Some(t) if is_unit_type(t))
}

fn is_unit_type(ty: &Type) -> bool {
    matches!(ty, Type::Tuple(t) if t.elems.is_empty())
}
