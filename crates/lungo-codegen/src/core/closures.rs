//! Which declarations can be functions of closures, and how those take their arguments.

use crate::CodegenError;
use lungo_bir::{Declaration, IrType};

/// Whether the declaration takes its arguments as an array, as Lean's boxed variants of
/// functions with more than 16 parameters do.
pub fn takes_arg_array(decl: &Declaration) -> bool {
    decl.params.len() > 16 && decl.name.ends_with("._boxed")
}

/// Checks that `user` may make a closure of `function`: every parameter is an object, and more than
/// 16 are taken as an array.
pub fn check_closure(user: &Declaration, function: &Declaration) -> Result<(), CodegenError> {
    let name = &function.name;
    if function.params.len() > 16 && !takes_arg_array(function) {
        return Err(CodegenError::adapter(
            &user.name,
            format!("closure over {name}, which has more than 16 parameters but is not a boxed variant"),
        ));
    }
    if function.params.iter().any(|p| p.ty == IrType::Void || p.ty.is_scalar()) {
        return Err(CodegenError::adapter(
            &user.name,
            format!("closure over {name}, whose parameters are not all boxed"),
        ));
    }
    Ok(())
}
